if not game or not workspace then
    return nil
end

local Players           = game:GetService("Players")
local RunService        = game:GetService("RunService")
local UserInputService   = game:GetService("UserInputService")
local TweenService       = game:GetService("TweenService")
local Lighting           = game:GetService("Lighting")
local HttpService        = game:GetService("HttpService")
local TeleportService    = game:GetService("TeleportService")
local StarterGui         = game:GetService("StarterGui")

local LocalPlayer = Players.LocalPlayer
if not LocalPlayer then
    return nil
end

local VERSION = "2.9.8-signal"

--===============================================================================================
-- 0.5 热重载：每次执行先销毁上一次的实例，不需要重进游戏
--===============================================================================================
local GUI_NAMES = {
    OnyxUI      = true,
    OnyxNotify  = true,
    OnyxStats   = true,
    OnyxESPLabels   = true,
    OnyxPill    = true,
    OnyxProfile = true,
}

local function collectGuiRoots()
    local roots = {}
    local ok, pg = pcall(function()
        return LocalPlayer:FindFirstChild("PlayerGui")
    end)
    if ok and pg then
        roots[#roots + 1] = pg
    end
    local ok2, core = pcall(function()
        return game:GetService("CoreGui")
    end)
    if ok2 and core then
        roots[#roots + 1] = core
    end
    return roots
end

local function isOurGui(obj)
    local ok, isGui = pcall(function()
        return obj:IsA("ScreenGui")
    end)
    if not ok or not isGui then
        return false
    end
    if GUI_NAMES[obj.Name] then
        return true
    end
    local ok2, flag = pcall(function()
        return obj:GetAttribute("Onyx")
    end)
    if ok2 and flag == true then
        return true
    end
    -- 旧版本或改名残留：统一以 Onyx 前缀识别
    if type(obj.Name) == "string" and (string.sub(obj.Name, 1, 4) == "Onyx" or string.sub(obj.Name, 1, 7) == "ReSwift") then
        return true
    end
    return false
end

local function purgeGuis()
    local removed = 0
    for _, root in ipairs(collectGuiRoots()) do
        local ok, children = pcall(function()
            return root:GetChildren()
        end)
        if ok and children then
            -- 先拷贝：销毁会改变子节点集合，直接遍历可能漏删
            local snapshot = {}
            for i = 1, #children do
                snapshot[i] = children[i]
            end
            for _, child in ipairs(snapshot) do
                if isOurGui(child) then
                    if pcall(function()
                        child:Destroy()
                    end) then
                        removed = removed + 1
                    end
                end
            end
        end
    end
    return removed
end

local function shutdownPrevious()
    local prev = _G.Onyx
    local hadPrev = type(prev) == "table"
    if hadPrev then
        -- 先把开关与参数快照下来，供新实例继承（没有文件权限时也能保持）
        if type(prev.exportState) == "function" then
            local ok, snapshot = pcall(prev.exportState)
            if ok and type(snapshot) == "table" then
                _G.__OnyxCarry = snapshot
            end
        end
        -- 新版实例：走完整卸载流程（停模块、断连接、销毁界面）
        if type(prev.unload) == "function" then
            pcall(prev.unload)
        end
        if _G.Onyx == prev then
            _G.Onyx = nil
        end
    end
    -- 兜底：清理残留界面（旧版本、卸载中途失败、改名克隆等）
    local removed = purgeGuis()
    return hadPrev, removed
end

-- 立即执行：必须早于配置加载，上一次的开关与参数才能被本次继承
local HAD_PREV, PURGED = shutdownPrevious()

--===============================================================================================
-- 1. 基础设施：日志
--===============================================================================================
local Log = {}
local PREFIX = "[Onyx]"

function Log.info(...)
    print(PREFIX, ...)
end

function Log.warn(...)
    warn(PREFIX, ...)
end

function Log.error(...)
    warn(PREFIX, "[错误]", ...)
end

-- 安全调用：任何异常都不向上抛出，保证模块互相隔离
local function safe(fn, ...)
    local ok, res = pcall(fn, ...)
    if not ok then
        Log.error(tostring(res))
        return nil
    end
    return res
end

--===============================================================================================
-- 1.5 生命周期：所有常驻连接与循环统一登记，卸载时一次性回收
--===============================================================================================
local Life = { alive = true, conns = {} }

local function track(conn)
    if conn ~= nil then
        table.insert(Life.conns, conn)
    end
    return conn
end

-- 语法糖：on(信号, 回调) 等价于登记后的 :Connect，便于整块替换不影响括号结构
-- 另外对逐帧信号做一次极轻的耗时统计（只是首尾各取一次 os.clock），
-- 用来说明"卡"到底是本脚本造成的，还是游戏本身造成的。
local Perf = { total = 0, worst = 0, calls = 0, tracked = 0, byModule = {}, owner = "core" }

local FRAME_SIGNALS = {}
local FRAME_NAMES = {
    Heartbeat = true,
    RenderStepped = true,
    Stepped = true,
    PreSimulation = true,
    PostSimulation = true,
}
do
    local function mark(sig)
        if sig then
            FRAME_SIGNALS[sig] = true
        end
    end
    mark(RunService.Heartbeat)
    mark(RunService.RenderStepped)
    mark(RunService.Stepped)
    mark(RunService.PreSimulation)
    mark(RunService.PostSimulation)
end

-- 同一个事件在 Roblox 里不一定每次返回同一条 Lua 引用，
-- 所以除了按对象比对，再按信号名兜底（tostring 得到的就是事件名）。
local function isFrameSignal(sig)
    if FRAME_SIGNALS[sig] then
        return true
    end
    local ok, name = pcall(tostring, sig)
    if ok and type(name) == "string" then
        for key in pairs(FRAME_NAMES) do
            if string.find(name, key, 1, true) then
                return true
            end
        end
    end
    return false
end

local function on(signal, fn)
    if isFrameSignal(signal) then
        -- 归属要在连接时快照：回调实际触发时 Perf.owner 早就被复位了
        local owner = Perf.owner
        Perf.tracked = Perf.tracked + 1
        local wrapped = function(...)
            local t0 = os.clock()
            fn(...)
            local d = os.clock() - t0
            Perf.total = Perf.total + d
            Perf.calls = Perf.calls + 1
            if d > Perf.worst then
                Perf.worst = d
            end
            local slot = Perf.byModule[owner]
            if slot then
                slot.sum = slot.sum + d
                if d > slot.worst then
                    slot.worst = d
                end
            else
                Perf.byModule[owner] = { sum = d, worst = d }
            end
        end
        return track(signal:Connect(wrapped))
    end
    return track(signal:Connect(fn))
end

local function isAlive()
    return Life.alive
end

local function disposeConnections()
    for i = #Life.conns, 1, -1 do
        local conn = Life.conns[i]
        Life.conns[i] = nil
        pcall(function()
            conn:Disconnect()
        end)
    end
end

--===============================================================================================
-- 2. 基础设施：事件总线（模块间唯一通信通道，单向广播、无回值依赖）
--===============================================================================================
local function newSignal()
    local sig = { handlers = {} }

    function sig:Connect(fn)
        local conn = { fn = fn, connected = true }
        table.insert(self.handlers, conn)
        function conn:Disconnect()
            self.connected = false
        end
        return conn
    end

    function sig:Fire(...)
        local snapshot = {}
        for i = 1, #self.handlers do
            snapshot[i] = self.handlers[i]
        end
        for i = 1, #snapshot do
            local c = snapshot[i]
            if c.connected then
                local ok, err = pcall(c.fn, ...)
                if not ok then
                    Log.error("事件总线处理出错: " .. tostring(err))
                end
            end
        end
    end

    return sig
end

local Bus = {
    moduleEnabled  = newSignal(),
    moduleDisabled = newSignal(),
    characterAdded = newSignal(),
    notify         = newSignal(),
}

--===============================================================================================
-- 3. 基础设施：配置持久化（执行器有文件权限则落盘，否则退化为内存）
--===============================================================================================
local Store = { data = {}, dirty = false }

local CONFIG_DIR  = "Onyx"
local CONFIG_FILE = CONFIG_DIR .. "/config.json"

local function fsReady()
    return type(writefile) == "function"
        and type(readfile) == "function"
        and type(isfile) == "function"
end

function Store:load()
    if not fsReady() then
        return
    end
    safe(function()
        if type(makefolder) == "function" and type(isfolder) == "function" and not isfolder(CONFIG_DIR) then
            makefolder(CONFIG_DIR)
        end
    end)
    if isfile(CONFIG_FILE) then
        safe(function()
            local raw = readfile(CONFIG_FILE)
            local ok, decoded = pcall(function()
                return HttpService:JSONDecode(raw)
            end)
            if ok and type(decoded) == "table" then
                self.data = decoded
            end
        end)
    end
end

function Store:flush()
    if not fsReady() then
        return
    end
    safe(function()
        writefile(CONFIG_FILE, HttpService:JSONEncode(self.data))
    end)
end

function Store:set(key, value)
    self.data[key] = value
    if not self.dirty then
        self.dirty = true
        task.delay(1, function()
            self.dirty = false
            self:flush()
        end)
    end
end

function Store:get(key, default)
    local v = self.data[key]
    if v == nil then
        return default
    end
    return v
end

Store:load()

-- 继承上一次执行的内存状态：热重载后开关与参数不丢（优先于磁盘里的旧值）
do
    local carry = _G.__OnyxCarry
    _G.__OnyxCarry = nil
    if type(carry) == "table" and type(carry.data) == "table" then
        for k, v in pairs(carry.data) do
            Store.data[k] = v
        end
    end
end

--===============================================================================================
-- 4. 基础设施：工具函数
--===============================================================================================
local Util = {}

function Util.getChar()
    return LocalPlayer.Character
end

function Util.getHum()
    local c = LocalPlayer.Character
    if not c then
        return nil
    end
    local h = c:FindFirstChildOfClass("Humanoid")
    if h and h.Health > 0 then
        return h
    end
    return nil
end

function Util.getHRP()
    local c = LocalPlayer.Character
    if not c then
        return nil
    end
    return c:FindFirstChild("HumanoidRootPart")
end

function Util.alive()
    return Util.getHum() ~= nil and Util.getHRP() ~= nil
end

function Util.httpRequest(opts)
    local req = nil
    if syn and syn.request then
        req = syn.request
    elseif http and http.request then
        req = http.request
    elseif type(http_request) == "function" then
        req = http_request
    elseif type(request) == "function" then
        req = request
    end
    if not req then
        return nil, "当前执行器不支持 HTTP 请求"
    end
    local ok, res = pcall(req, opts)
    if not ok or type(res) ~= "table" then
        return nil, "请求失败"
    end
    return res
end

function Util.round(n, step)
    if step and step > 0 then
        return math.floor(n / step + 0.5) * step
    end
    return n
end

-- 玩家名显示：用户名（显示名）。DisplayName 是可以随便改的那个，Name 是唯一用户名。
-- 两者相同（或读不到）时只显示用户名，避免出现「名字（名字）」。
function Util.playerLabel(plr)
    if plr == nil then
        return ""
    end
    local name = tostring(plr.Name or "")
    local dn
    pcall(function()
        dn = plr.DisplayName
    end)
    if type(dn) == "string" and dn ~= "" and dn ~= name then
        return string.format("%s（%s）", name, dn)
    end
    return name
end

function Util.trimNumber(n)
    if n % 1 == 0 then
        return tostring(math.floor(n))
    end
    return string.format("%.1f", n)
end

-- 实例创建助手
-- 属性名写错时不让整个界面 / 模块一起挂掉：跳过该属性并提示一次。
-- 用 (类名, 属性名) 做缓存，只有首次赋值走 pcall，之后都是直写。
local _propKind = {}
local function assignProp(obj, key, value)
    obj[key] = value
end

local function inst(class, props, parent)
    local obj = Instance.new(class)
    local known = _propKind[class]
    if not known then
        known = {}
        _propKind[class] = known
    end
    for k, v in pairs(props or {}) do
        local kind = known[k]
        if kind == nil then
            if pcall(assignProp, obj, k, v) then
                known[k] = true
            else
                known[k] = false
                Log.warn("已忽略无效属性 " .. tostring(k) .. "（" .. tostring(class) .. "）")
            end
        elseif kind then
            obj[k] = v
        end
    end
    if parent then
        obj.Parent = parent
    end
    -- 给本脚本创建的界面打标记，下次执行时据此精确清理，不误伤其它插件
    if class == "ScreenGui" then
        pcall(function()
            obj:SetAttribute("Onyx", true)
        end)
    end
    return obj
end

local function corner(obj, r)
    inst("UICorner", { CornerRadius = UDim.new(0, r or 6) }, obj)
    return obj
end

local function pad(obj, px)
    inst("UIPadding", {
        PaddingLeft = UDim.new(0, px),
        PaddingRight = UDim.new(0, px),
        PaddingTop = UDim.new(0, px),
        PaddingBottom = UDim.new(0, px),
    }, obj)
    return obj
end

--===============================================================================================
-- 4.5 界面基础：ONYX / SIGNAL 设计体系
--------------------------------------------------------------------------------------------------
--  这一节把「视觉决策」固化成一份可查询的表，界面代码只引用、不即兴发挥。
--
--  设计范式：播控台（Control Deck），不是设置窗口。
--    · 全屏浸入：一层压暗的网格场 + 一块居中的直角刊头版面，没有传统窗口标题栏。
--    · 信息组织靠「编号 + 大字号 + 1px 细线」，不靠卡片堆叠和圆角容器。
--    · 一个模块 = 一路信号通道（数量由注册表决定）；左列是通道索引，中列是工作区，右列是遥测，底部是磁带。
--    · 色彩：墨黑底 / 骨白字 / 单一酸性青柠信号色；三级灰只允许出现在文字与细线上。
--    · 字阶跨度极大（9px 标签 → 64px 刊头），靠对比而非靠描边建立层级。
--    · 留白：列内 32px、行高 56px、刊头 104px，宁可少放内容也不压缩呼吸。
--
--  兼容性契约（不可更改）：
--    · Palette / WHITE / BLACK / C_* / stroke() 被模块层直接引用，键名与签名保持。
--    · UIKit 的全部公开方法名、参数、返回类型保持。
--    · section 的字段与 :SetOn / :SetMeta / :Fail / :Expand / :Activate 保持。
--    · ui:Label / ui:Stat 返回可直接写 .Text / .TextColor3 的 TextLabel。
--    · ui:List 返回可直接增删 GuiObject 子项的 ScrollingFrame。
--===============================================================================================

local TextService = game:GetService("TextService")

local Palette = {
    bg      = Color3.fromRGB(8, 9, 11),        -- 版面底
    sunken  = Color3.fromRGB(13, 15, 19),      -- 凹陷面（列表 / 输入框）
    surface = Color3.fromRGB(16, 19, 24),      -- 遥测 / 磁带 / 通知
    raised  = Color3.fromRGB(25, 29, 36),      -- 可交互行的悬停底

    text    = Color3.fromRGB(244, 241, 234),   -- 骨白
    text2   = Color3.fromRGB(155, 161, 171),
    text3   = Color3.fromRGB(92, 98, 108),

    accent     = Color3.fromRGB(214, 255, 63),  -- 酸性青柠：唯一信号色
    accentSoft = Color3.fromRGB(234, 255, 168),
    accentInk  = Color3.fromRGB(226, 255, 128), -- 暗底上的高对比信号色（模块层实时读数用）
    accentGlow = Color3.fromRGB(182, 232, 255),

    ok     = Color3.fromRGB(123, 224, 160),
    warn   = Color3.fromRGB(255, 196, 107),
    danger = Color3.fromRGB(255, 107, 107),
}

local WHITE = Color3.new(1, 1, 1)
local BLACK = Color3.new(0, 0, 0)

-- 旧常量名保留：模块层里的玩家资料卡、路点标签仍直接引用
local C_BG    = Palette.bg
local C_PANEL = Palette.surface
local C_CARD  = Palette.raised
local C_LINE  = Palette.raised
local C_TEXT  = Palette.text
local C_SUB   = Palette.text2
local C_MUTE  = Palette.text3

-- 间距刻度：8 的倍数 + 一个 4 的微调位
local SPACE = { xs = 4, sm = 8, md = 16, lg = 24, xl = 32, xxl = 48 }

-- 圆角刻度：外框 > 卡片 > 控件 > 微小零件。所有组件只引用令牌，不各写各的半径。
-- 结构性的 1px 细线（hairline / vline）保持直线，避免版面糊成一团圆角。
local RADIUS = {
    stage   = 20,   -- 主版面外框
    card    = 10,   -- 卡片 / 通道行 / 列表 / 提示块 / 通知
    control = 8,    -- 按钮 / 输入框 / 开关 / 状态标签
    chip    = 10,   -- 横向通道胶囊
    small   = 4,    -- 信号格 / 细条
}

-- 版面尺寸（逻辑像素，实际由 UIScale 缩放）
local STAGE_W, STAGE_H = 1180, 660
local MAST_H, MAST_H_MID, MAST_H_COMPACT = 104, 92, 72
local TAPE_H, TAPE_H_MID, TAPE_H_COMPACT = 34, 46, 42
local COL_L, COL_L_MID = 260, 224
local COL_R = 216
local WIDE_AT, MID_AT = 1040, 720
local MIN_SCALE = 0.55

-- 字阶：角色 → 字号 / 字重 / 字体 / 用途
local TYPE = {
    brand    = { size = 64, font = Enum.Font.GothamBlack, color = Palette.text },  -- 刊头
    display  = { size = 48, font = Enum.Font.GothamBlack, color = Palette.text },  -- 模块大标题
    readBig  = { size = 42, font = Enum.Font.GothamBlack, color = Palette.text },  -- 遥测大数
    ghost    = { size = 30, font = Enum.Font.GothamBlack, color = Palette.text3 }, -- 通道幽灵数字
    channel  = { size = 10, font = Enum.Font.GothamBold,  color = Palette.text3 }, -- 栏目标签
    navGroup = { size = 10, font = Enum.Font.GothamBold,  color = Palette.text3 },
    nav      = { size = 15, font = Enum.Font.GothamMedium,color = Palette.text2 },
    navOn    = { size = 15, font = Enum.Font.GothamBold,  color = Palette.text },
    paneTitle= { size = 26, font = Enum.Font.Gotham,      color = Palette.text },
    paneDesc = { size = 12, font = Enum.Font.Gotham,      color = Palette.text2 },
    field    = { size = 13, font = Enum.Font.GothamMedium,color = Palette.text },
    caption  = { size = 11, font = Enum.Font.Gotham,      color = Palette.text2 },
    micro    = { size = 9,  font = Enum.Font.Gotham,      color = Palette.text3 },
    value    = { size = 22, font = Enum.Font.Code,        color = Palette.text },
    stat     = { size = 13, font = Enum.Font.Code,        color = Palette.text },
    tape     = { size = 10, font = Enum.Font.GothamBold,  color = Palette.text3 },
}

-- 动效：一档基础时长、一档缓动；入场与转场允许更长的独立档位
local MOTION = {
    fast  = 0.14,
    base  = 0.28,
    slow  = 0.55,
    wipe  = 0.18,
    trans = 0.34,    -- 开 / 收主面板的合拢 / 展开时长（不遮屏）
    pillOut = 0.18,  -- 胶囊退场时长
    ease  = Enum.EasingStyle.Quint,
    back  = Enum.EasingStyle.Back,
    sine  = Enum.EasingStyle.Sine,
    expo  = Enum.EasingStyle.Exponential,
    linear= Enum.EasingStyle.Linear,
}

-- 通用工具 -------------------------------------------------------------------------------------
local function mix(a, b, t)
    return Color3.new(a.R + (b.R - a.R) * t, a.G + (b.G - a.G) * t, a.B + (b.B - a.B) * t)
end
local function lighten(c, amount) return mix(c, WHITE, amount) end
local function darken(c, amount) return mix(c, BLACK, amount) end

-- 所有补间统一走这里：对象被销毁或属性不可写时静默跳过
local function tw(obj, seconds, props, style, dir)
    local ok, tween = pcall(function()
        return TweenService:Create(
            obj,
            TweenInfo.new(seconds or MOTION.base, style or MOTION.ease, dir or Enum.EasingDirection.Out),
            props
        )
    end)
    if ok and tween then
        pcall(function() tween:Play() end)
    end
    return tween
end

local function hoverEnabled()
    local touchOnly = UserInputService.TouchEnabled and not UserInputService.MouseEnabled
    return not touchOnly
end

local function stroke(parent, color, transparency, thickness)
    return inst("UIStroke", {
        Color = color or WHITE,
        Thickness = thickness or 1,
        Transparency = transparency == nil and 0.9 or transparency,
    }, parent)
end

local function overlay(parent, transparency, radius)
    local f = inst("Frame", {
        Size = UDim2.new(1, 0, 1, 0),
        BackgroundColor3 = WHITE,
        BackgroundTransparency = transparency == nil and 0.96 or transparency,
        BorderSizePixel = 0,
        ZIndex = 0,
    }, parent)
    if radius then corner(f, radius) end
    f.Active = false
    return f
end

-- 1px 细线：本设计里唯一的「分隔」手段，不用色块、不用阴影
local function hairline(parent, transparency)
    return inst("Frame", {
        Size = UDim2.new(1, 0, 0, 1),
        BackgroundColor3 = WHITE,
        BackgroundTransparency = transparency == nil and 0.9 or transparency,
        BorderSizePixel = 0,
    }, parent)
end

local function vline(parent, transparency)
    return inst("Frame", {
        Size = UDim2.new(0, 1, 1, 0),
        BackgroundColor3 = WHITE,
        BackgroundTransparency = transparency == nil and 0.9 or transparency,
        BorderSizePixel = 0,
    }, parent)
end

local function listLayout(parent, padding, horizontal)
    return inst("UIListLayout", {
        FillDirection = horizontal and Enum.FillDirection.Horizontal or Enum.FillDirection.Vertical,
        SortOrder = Enum.SortOrder.LayoutOrder,
        Padding = UDim.new(0, padding or 0),
        VerticalAlignment = Enum.VerticalAlignment.Top,
    }, parent)
end

local function gridLayout(parent, cellW, cellH, padX, padY)
    return inst("UIGridLayout", {
        CellSize = UDim2.new(0, cellW, 0, cellH),
        CellPadding = UDim2.new(0, padX, 0, padY),
        FillDirection = Enum.FillDirection.Horizontal,
        SortOrder = Enum.SortOrder.LayoutOrder,
        HorizontalAlignment = Enum.HorizontalAlignment.Left,
        VerticalAlignment = Enum.VerticalAlignment.Top,
    }, parent)
end

local function text(parent, role, str, color)
    local t = TYPE[role] or TYPE.field
    return inst("TextLabel", {
        Size = UDim2.new(1, 0, 0, t.size + 6),
        BackgroundTransparency = 1,
        Font = t.font or Enum.Font.Gotham,
        TextSize = t.size,
        TextColor3 = color or t.color,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Center,
        TextTruncate = Enum.TextTruncate.AtEnd,
        Text = str or "",
    }, parent)
end

local function mono(parent, role, str, color)
    local lbl = text(parent, role, str, color)
    lbl.Font = Enum.Font.Code
    return lbl
end

-- 悬停变色：只允许 GuiObject
local function hover(obj, prop, normal, hot, seconds)
    if not hoverEnabled() then return end
    local ok, isGui = pcall(function() return obj:IsA("GuiObject") end)
    if not ok or not isGui then return end
    obj.MouseEnter:Connect(function()
        tw(obj, seconds or MOTION.fast, { [prop] = hot })
    end)
    obj.MouseLeave:Connect(function()
        tw(obj, MOTION.base, { [prop] = normal })
    end)
end

local function strokeHover(host, edge, normal, hot)
    if not hoverEnabled() or not edge then return end
    host.MouseEnter:Connect(function() tw(edge, MOTION.fast, { Transparency = hot }) end)
    host.MouseLeave:Connect(function() tw(edge, MOTION.base, { Transparency = normal }) end)
end

local function press(obj)
    local scale = obj:FindFirstChildOfClass("UIScale")
    if not scale then scale = inst("UIScale", { Scale = 1 }, obj) end
    obj.MouseButton1Down:Connect(function() tw(scale, 0.08, { Scale = 0.982 }) end)
    obj.MouseButton1Up:Connect(function() tw(scale, 0.18, { Scale = 1 }, MOTION.back) end)
    obj.MouseLeave:Connect(function() tw(scale, 0.18, { Scale = 1 }) end)
end

-- 按压涟漪：从中心扩散的一圈信号色，0.4 秒后自毁
local function ripple(host, color)
    local r = inst("Frame", {
        Name = "Ripple",
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.new(0.5, 0, 0.5, 0),
        Size = UDim2.new(0, 8, 0, 8),
        BackgroundColor3 = color or Palette.accent,
        BackgroundTransparency = 0.72,
        BorderSizePixel = 0,
        ZIndex = 12,
        Active = false,
    }, host)
    corner(r, RADIUS.card)
    tw(r, 0.42, { Size = UDim2.new(1, 40, 1, 40), BackgroundTransparency = 1 }, MOTION.expo)
    task.delay(0.46, function()
        if r and r.Parent then pcall(function() r:Destroy() end) end
    end)
end

local function resolveParent(parent)
    if type(parent) == "table" then
        local body = rawget(parent, "body")
        if body then return body end
    end
    return parent
end

local function sectionOf(parent)
    if type(parent) == "table" and rawget(parent, "body") ~= nil and rawget(parent, "Activate") ~= nil then
        return parent
    end
    return nil
end

-- 控件序号：Instance 不能挂自定义字段，按容器记账
local orderCount = setmetatable({}, { __mode = "k" })
local function nextOrder(parent)
    local key = resolveParent(parent)
    orderCount[key] = (orderCount[key] or 0) + 1
    return orderCount[key]
end

-- 零件：箭头（一条横线 + 两根短棒），比字体字符更可控
local function makeChevron(parent, box, color)
    local size = box or 14
    local holder = inst("Frame", {
        Size = UDim2.new(0, size, 0, size),
        BackgroundTransparency = 1,
        Active = false,
    }, parent)
    local c = color or Palette.text3
    local line = inst("Frame", {
        Size = UDim2.new(0, size - 3, 0, 1.2),
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.new(0.5, 0, 0.5, 0),
        BackgroundColor3 = c,
        BorderSizePixel = 0,
    }, holder)
    local function bar(cx, cy, rot)
        local b = inst("Frame", {
            Size = UDim2.new(0, 4.5, 0, 1.2),
            AnchorPoint = Vector2.new(0.5, 0.5),
            Position = UDim2.new(0, cx, 0, cy),
            Rotation = rot,
            BackgroundColor3 = c,
            BorderSizePixel = 0,
        }, holder)
        return b
    end
    local up = bar(size - 3, size / 2 - 1.6, 45)
    local down = bar(size - 3, size / 2 + 1.6, -45)

    local api = { holder = holder, line = line, up = up, down = down }
    function api.set(open, animate)
        local target = open and 90 or 0
        local col = open and Palette.accent or c
        if animate then
            tw(holder, MOTION.base, { Rotation = target }, MOTION.back)
            tw(line, MOTION.fast, { BackgroundColor3 = col })
            tw(up, MOTION.fast, { BackgroundColor3 = col })
            tw(down, MOTION.fast, { BackgroundColor3 = col })
        else
            holder.Rotation = target
            line.BackgroundColor3 = col
            up.BackgroundColor3 = col
            down.BackgroundColor3 = col
        end
    end
    api.set(false, false)
    return api
end

-- 零件：分段式 ON/OFF 开关。滑块在左右半区之间移动，不是普通圆点开关。
local function makeSwitch(parent, width, height)
    local w, h = width or 108, height or 36
    local holder = inst("Frame", {
        Size = UDim2.new(0, w + 8, 0, h + 8),
        BackgroundTransparency = 1,
    }, parent)

    local glow = inst("Frame", {
        Size = UDim2.new(1, 0, 1, 0),
        BackgroundColor3 = Palette.accent,
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ZIndex = 1,
    }, holder)
    corner(glow, RADIUS.card)

    local btn = inst("TextButton", {
        Size = UDim2.new(0, w, 0, h),
        Position = UDim2.new(0, 4, 0, 4),
        BackgroundColor3 = Palette.sunken,
        Text = "",
        AutoButtonColor = false,
        BorderSizePixel = 0,
        ZIndex = 2,
    }, holder)
    corner(btn, RADIUS.control)
    local ring = stroke(btn, WHITE, 0.86)

    local fill = inst("Frame", {
        Size = UDim2.new(0.5, -3, 1, -6),
        Position = UDim2.new(0, 3, 0, 3),
        BackgroundColor3 = Palette.raised,
        BorderSizePixel = 0,
        ZIndex = 3,
        Active = false,
    }, btn)
    corner(fill, RADIUS.control)
    local fillEdge = stroke(fill, WHITE, 0.94)

    local offLbl = mono(btn, "tape", "OFF", Palette.text)
    offLbl.Position = UDim2.new(0, 0, 0, 0)
    offLbl.Size = UDim2.new(0.5, 0, 1, 0)
    offLbl.TextXAlignment = Enum.TextXAlignment.Center
    offLbl.ZIndex = 4
    local onLbl = mono(btn, "tape", "ON", Palette.text3)
    onLbl.Position = UDim2.new(0.5, 0, 0, 0)
    onLbl.Size = UDim2.new(0.5, 0, 1, 0)
    onLbl.TextXAlignment = Enum.TextXAlignment.Center
    onLbl.ZIndex = 4

    local gate = {
        holder = holder, button = btn, knob = fill, glow = glow,
        ring = ring, offLbl = offLbl, onLbl = onLbl, fillEdge = fillEdge, on = false,
    }

    function gate.render(on, accent, animate)
        gate.on = on and true or false
        local target = gate.on and UDim2.new(0.5, 0, 0, 3) or UDim2.new(0, 3, 0, 3)
        local fillColor = gate.on and (accent or Palette.accent) or Palette.raised
        local offColor = gate.on and Palette.text3 or Palette.text
        local onColor = gate.on and Palette.bg or Palette.text3
        local glowT = gate.on and 0.88 or 1
        local ringT = gate.on and 0.62 or 0.86
        local edgeT = gate.on and 1 or 0.94
        if animate then
            tw(fill, 0.24, { Position = target, BackgroundColor3 = fillColor }, MOTION.back)
            tw(glow, MOTION.base, { BackgroundTransparency = glowT })
            tw(ring, MOTION.base, { Transparency = ringT })
            tw(fillEdge, MOTION.base, { Transparency = edgeT })
        else
            fill.Position = target
            fill.BackgroundColor3 = fillColor
            glow.BackgroundTransparency = glowT
            ring.Transparency = ringT
            fillEdge.Transparency = edgeT
        end
        offLbl.TextColor3 = offColor
        onLbl.TextColor3 = onColor
    end

    gate.render(false, Palette.accent, false)
    return gate
end

--===============================================================================================
-- 5. 基础设施：信号日志通知
--    贴屏幕右下角的一行「日志条目」：时间戳 + 正文 + 右端信号色竖条。
--    竖条钉在右边缘，让整叠日志有个明确的对齐锚点；从右侧滑入、向右侧退场。
--    对外仍只暴露 Notify.push(text, kind)，kind = info / success / warning / error。
--===============================================================================================
local Notify = {}

local notifyGui
local notifyStack
local notifyOrder = 0
local NOTIFY_MAX = 4
local NOTIFY_LIFE = 4.2

local function ensureNotifyGui()
    if notifyGui and notifyGui.Parent then return end
    local pg = LocalPlayer:FindFirstChild("PlayerGui")
    if not pg then return end
    notifyGui = inst("ScreenGui", {
        Name = "OnyxNotify",
        ResetOnSpawn = false,
        IgnoreGuiInset = true,
        DisplayOrder = 1002,
        ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
    }, pg)
    -- 窄屏收窄，避免右下角这叠日志顶到屏幕外
    local vw = 1280
    pcall(function()
        local cam = workspace.CurrentCamera
        if cam and cam.ViewportSize and cam.ViewportSize.X > 0 then vw = cam.ViewportSize.X end
    end)
    local stackW = math.clamp(math.floor(vw - 32), 220, 340)
    notifyStack = inst("Frame", {
        Name = "Log",
        BackgroundTransparency = 1,
        AnchorPoint = Vector2.new(1, 1),
        Position = UDim2.new(1, -16, 1, -14),
        Size = UDim2.new(0, stackW, 0, 240),
    }, notifyGui)
    local layout = listLayout(notifyStack, 6, false)
    layout.VerticalAlignment = Enum.VerticalAlignment.Bottom
    layout.HorizontalAlignment = Enum.HorizontalAlignment.Right
end

local function kindAccent(kind)
    if kind == "success" then return Palette.ok end
    if kind == "warning" then return Palette.warn end
    if kind == "error" then return Palette.danger end
    return Notify.accent or Palette.accent
end

local function dismiss(card)
    if not card or not card.Parent then return end
    tw(card, 0.2, { BackgroundTransparency = 1, Position = UDim2.new(0, 18, 0, 0) })
    for _, d in ipairs(card:GetDescendants()) do
        if d:IsA("TextLabel") then
            tw(d, 0.16, { TextTransparency = 1 })
        elseif d:IsA("Frame") then
            tw(d, 0.16, { BackgroundTransparency = 1 })
        elseif d:IsA("UIStroke") then
            tw(d, 0.16, { Transparency = 1 })
        end
    end
    task.delay(0.24, function()
        if card and card.Parent then pcall(function() card:Destroy() end) end
    end)
end

function Notify.push(str, kind)
    ensureNotifyGui()
    if not notifyStack then return end
    local accent = kindAccent(kind)

    local live = {}
    for _, child in ipairs(notifyStack:GetChildren()) do
        if child:IsA("GuiObject") then live[#live + 1] = child end
    end
    if #live >= NOTIFY_MAX then
        table.sort(live, function(a, b) return (a.LayoutOrder or 0) < (b.LayoutOrder or 0) end)
        for i = 1, #live - NOTIFY_MAX + 1 do dismiss(live[i]) end
    end

    notifyOrder = notifyOrder + 1
    local card = inst("TextButton", {
        Name = "Entry",
        Size = UDim2.new(1, 0, 0, 38),
        BackgroundColor3 = Palette.surface,
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        Text = "",
        AutoButtonColor = false,
        LayoutOrder = notifyOrder,
        Position = UDim2.new(0, 18, 0, 0),
        ClipsDescendants = true,
    }, notifyStack)
    corner(card, RADIUS.card)
    local cardStroke = stroke(card, WHITE, 1)

    local bar = inst("Frame", {
        Position = UDim2.new(1, -3, 0, 0),
        Size = UDim2.new(0, 3, 1, 0),
        BackgroundColor3 = accent,
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
    }, card)

    local stamp = mono(card, "micro", os.date("%H:%M:%S"), Palette.text3)
    stamp.Position = UDim2.new(0, 14, 0, 0)
    stamp.Size = UDim2.new(0, 54, 1, 0)
    stamp.TextTransparency = 1

    local msg = text(card, "caption", tostring(str), Palette.text)
    msg.Position = UDim2.new(0, 76, 0, 0)
    msg.Size = UDim2.new(1, -92, 1, 0)
    msg.TextTransparency = 1
    msg.TextTruncate = Enum.TextTruncate.AtEnd

    tw(card, 0.3, { BackgroundTransparency = 0.04, Position = UDim2.new(0, 0, 0, 0) })
    tw(cardStroke, 0.3, { Transparency = 0.86 })
    tw(bar, 0.3, { BackgroundTransparency = 0 })
    tw(stamp, 0.3, { TextTransparency = 0 })
    tw(msg, 0.3, { TextTransparency = 0 })

    local dismissed = false
    card.MouseButton1Click:Connect(function()
        if dismissed then return end
        dismissed = true
        dismiss(card)
    end)
    task.delay(NOTIFY_LIFE, function()
        dismissed = true
        dismiss(card)
    end)
end

Bus.notify:Connect(function(str, kind) Notify.push(str, kind) end)

--===============================================================================================
-- 6. 基础设施：快捷键
--    输入框获得焦点时不响应热键，避免在搜索框里打 / 或 Esc 把面板弄没了
--===============================================================================================
local Keys = { binds = {} }
function Keys.bind(keyName, fn, description)
    table.insert(Keys.binds, { key = keyName, fn = fn, desc = description })
end

on(UserInputService.InputBegan, function(input, processed)
    if processed then return end
    if input.UserInputType ~= Enum.UserInputType.Keyboard then return end
    local okFocus, focused = pcall(function() return UserInputService:GetFocusedTextBox() end)
    if okFocus and focused then return end
    for i = 1, #Keys.binds do
        local b = Keys.binds[i]
        if input.KeyCode == Enum.KeyCode[b.key] then
            local ok, err = pcall(b.fn)
            if not ok then Log.error("热键 " .. tostring(b.key) .. " 执行出错: " .. tostring(err)) end
        end
    end
end)

--===============================================================================================
-- 7. 界面套件：ONYX / SIGNAL 播控台
--    结构：scrim（全屏网格场）+ stage（直角版面）
--      stage = masthead / [index | workstage | telemetry] / tape
--    三档排布：WIDE 三列 → MID 两列 → COMPACT 单列 + 横向通道带
--    所有模块仍各自 build 一次，只渲染到自己的 body，选中谁显示谁。
--===============================================================================================
local UIKit = {}
UIKit.__index = UIKit

local function viewportSize()
    local cam = workspace.CurrentCamera
    local vp = cam and cam.ViewportSize
    if vp and vp.X and vp.X > 0 then return vp.X, vp.Y end
    return 1280, 720
end

local function place(frame, x, y, w, h)
    frame.Position = UDim2.new(0, x, 0, y)
    frame.Size = UDim2.new(0, w, 0, h)
end

-- 7.1 构建 -------------------------------------------------------------------------------------
function UIKit.new()
    local self = setmetatable({}, UIKit)
    self.accent = Palette.accent
    self.sections = {}
    self.groups = {}
    self.open = true
    self.onAllToggle = nil
    self.winW, self.winH = STAGE_W, STAGE_H
    self.uiScale = 1
    self.mode = "WIDE"
    self.current = nil
    self.accentHooks = setmetatable({}, { __mode = "k" })
    self._wipeToken = 0
    self._transToken = 0

    local pg = LocalPlayer:WaitForChild("PlayerGui")
    local gui = inst("ScreenGui", {
        Name = "OnyxUI",
        ResetOnSpawn = false,
        IgnoreGuiInset = true,
        -- 压到 997 帧率条之下：全屏压暗层不该把常驻 HUD 读数一起压暗
        DisplayOrder = 996,
        ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
    }, pg)
    self.gui = gui

    -- ① 全屏压暗层 + 网格 + 缓慢漂移的信号光带 -------------------------------------------------
    local scrim = inst("Frame", {
        Name = "Scrim",
        Size = UDim2.new(1, 0, 1, 0),
        BackgroundColor3 = BLACK,
        BackgroundTransparency = 0.58,
        BorderSizePixel = 0,
    }, gui)
    self.scrim = scrim

    for i = 1, 26 do
        local g = inst("Frame", {
            Size = UDim2.new(0, 1, 1, 0),
            Position = UDim2.new(0, (i - 1) * 64, 0, 0),
            BackgroundColor3 = WHITE,
            BackgroundTransparency = 0.975,
            BorderSizePixel = 0,
            Active = false,
        }, scrim)
        g.Name = "GridV"
    end
    for i = 1, 16 do
        local g = inst("Frame", {
            Size = UDim2.new(1, 0, 0, 1),
            Position = UDim2.new(0, 0, 0, (i - 1) * 64),
            BackgroundColor3 = WHITE,
            BackgroundTransparency = 0.975,
            BorderSizePixel = 0,
            Active = false,
        }, scrim)
        g.Name = "GridH"
    end

    local sweep = inst("Frame", {
        Name = "Sweep",
        Size = UDim2.new(0, 260, 1, 0),
        Position = UDim2.new(0, -260, 0, 0),
        BackgroundColor3 = Palette.accent,
        BackgroundTransparency = 0.955,
        BorderSizePixel = 0,
        Active = false,
    }, scrim)
    inst("UIGradient", {
        Rotation = 0,
        Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0, 1),
            NumberSequenceKeypoint.new(0.5, 0),
            NumberSequenceKeypoint.new(1, 1),
        }),
    }, sweep)
    self.sweep = sweep
    self.accentHooks[sweep] = function(color) sweep.BackgroundColor3 = color end

    -- ② 版面本体：直角、1px 描边、无窗口按钮条 -------------------------------------------------
    -- 版面保持普通 Frame（ClipsDescendants 开）：开收时上下向中线合拢成一条扫描线，
    -- 靠几何退场而不是全屏遮罩，也不需要把整块版面渲染成纹理（那样缩放时文字会糊）。
    local root = inst("Frame", {
        Name = "Stage",
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.new(0.5, 0, 0.5, 0),
        Size = UDim2.new(0, STAGE_W, 0, STAGE_H),
        BackgroundColor3 = Palette.bg,
        BorderSizePixel = 0,
        ClipsDescendants = true,
    }, gui)
    self.root = root
    self.rootStroke = stroke(root, WHITE, 0.86)
    corner(root, RADIUS.stage)
    self.scaleObj = inst("UIScale", { Scale = 1 }, root)

    -- 指针光晕：三层同心圆，跟鼠标慢慢走，压在内容之下
    self.halo = {}
    for i, spec in ipairs({ { size = 360, t = 0.955 }, { size = 240, t = 0.968 }, { size = 130, t = 0.978 } }) do
        local h = inst("Frame", {
            Name = "Halo" .. i,
            AnchorPoint = Vector2.new(0.5, 0.5),
            Size = UDim2.new(0, spec.size, 0, spec.size),
            BackgroundColor3 = Palette.accent,
            BackgroundTransparency = spec.t,
            BorderSizePixel = 0,
            ZIndex = 0,
            Active = false,
        }, root)
        corner(h, spec.size / 2)
        self.halo[i] = h
        self.accentHooks[h] = function(color) h.BackgroundColor3 = color end
    end

    -- ③ 刊头 -----------------------------------------------------------------------------------
    local mast = inst("Frame", {
        Name = "Masthead",
        BackgroundTransparency = 1,
    }, root)
    self.mast = mast

    local wordmark = text(mast, "brand", "ONY", Palette.text)
    wordmark.Position = UDim2.new(0, SPACE.xl, 0, 8)
    wordmark.Size = UDim2.new(0, 300, 0, 74)
    wordmark.Font = Enum.Font.GothamBlack
    self.wordmark = wordmark

    -- 刊头只保留 "ONY"，最后一个 X 单独用信号色渲染（按实测字宽精确对位）
    local accentX = text(mast, "brand", "X", Palette.accent)
    accentX.Font = Enum.Font.GothamBlack
    accentX.TextXAlignment = Enum.TextXAlignment.Left
    accentX.Size = UDim2.new(0, 90, 0, 74)
    self.accentX = accentX
    self.accentHooks[accentX] = function(color) accentX.TextColor3 = color end

    local accentMark = inst("Frame", {
        Name = "AccentMark",
        Size = UDim2.new(0, 8, 0, 8),
        BackgroundColor3 = Palette.accent,
        BorderSizePixel = 0,
    }, mast)
    self.accentMark = accentMark
    self.accentHooks[accentMark] = function(color) accentMark.BackgroundColor3 = color end

    -- 副行不放总数：模块数量随注册表变化，任何写死的数字都会过时。
    -- 真实数量只看右侧遥测（bigNumCap / tapeCounter）：由 refreshUiStats → UIKit:SetStats
    -- 按 #Registry.order 统一写入，不在这里拼字符串。
    local subline = text(mast, "channel", "CONTROL DECK   /   BUILD " .. tostring(VERSION), Palette.text3)
    subline.Position = UDim2.new(0, SPACE.xl + 2, 0, 76)
    subline.Size = UDim2.new(0, 400, 0, 16)
    self.subline = subline

    -- 竖线 + 实时时钟 + LIVE 呼吸点
    local mRule = vline(mast, 0.88)
    self.mRule = mRule
    local clock = mono(mast, "stat", os.date("%H:%M:%S"), Palette.text2)
    clock.TextSize = 14
    self.clockLbl = clock
    local liveDot = inst("Frame", {
        Size = UDim2.new(0, 6, 0, 6),
        BackgroundColor3 = Palette.accent,
        BackgroundTransparency = 0.2,
        BorderSizePixel = 0,
    }, mast)
    corner(liveDot, 3)
    self.liveDot = liveDot
    self.accentHooks[liveDot] = function(color) liveDot.BackgroundColor3 = color end
    local liveLbl = text(mast, "channel", "LIVE", Palette.text3)
    liveLbl.Size = UDim2.new(0, 40, 0, 14)
    self.liveLbl = liveLbl

    -- 刊头时间标尺：把字标与实时读数之间的空白死区变成低对比时间轴。
    -- 纯装饰，所有节点 Active=false，不拦截任何指针事件。
    local ruler = inst("Frame", {
        Name = "TimecodeRuler",
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ClipsDescendants = true,
        Active = false,
    }, mast)
    self.ruler = ruler
    local rulerLbl = mono(ruler, "micro", "SIGNAL TIMELINE   /   24H SCAN", Palette.text3)
    rulerLbl.Size = UDim2.new(0, 260, 0, 14)
    self.rulerLbl = rulerLbl
    local rulerBase = inst("Frame", {
        BackgroundColor3 = WHITE,
        BackgroundTransparency = 0.88,
        BorderSizePixel = 0,
        Active = false,
    }, ruler)
    self.rulerBase = rulerBase
    self.rulerTicks = {}
    for i = 0, 20 do
        local major = (i % 5 == 0)
        local tickObj = inst("Frame", {
            BackgroundColor3 = WHITE,
            BackgroundTransparency = major and 0.70 or 0.88,
            BorderSizePixel = 0,
            Active = false,
        }, ruler)
        table.insert(self.rulerTicks, { node = tickObj, major = major, at = i / 20 })
    end
    local rulerHead = inst("Frame", {
        BackgroundColor3 = Palette.accent,
        BorderSizePixel = 0,
        Active = false,
    }, ruler)
    self.rulerPlayhead = rulerHead
    self.accentHooks[rulerHead] = function(color) rulerHead.BackgroundColor3 = color end
    -- 播放头顶端的信号块做成子节点，横扫时自然跟随
    local rulerCap = inst("Frame", {
        BackgroundColor3 = Palette.accent,
        BorderSizePixel = 0,
        Size = UDim2.new(0, 8, 0, 3),
        Position = UDim2.new(0, -3, 0, -3),
        Active = false,
    }, rulerHead)
    self.accentHooks[rulerCap] = function(color) rulerCap.BackgroundColor3 = color end

    -- 关闭：一个 32px 的方形描边按钮，没有窗口控件组
    local closeBtn = inst("TextButton", {
        Name = "Close",
        Size = UDim2.new(0, 32, 0, 32),
        BackgroundColor3 = WHITE,
        BackgroundTransparency = 1,
        Text = "×",
        Font = Enum.Font.GothamBold,
        TextSize = 20,
        TextColor3 = Palette.text2,
        AutoButtonColor = false,
        BorderSizePixel = 0,
    }, mast)
    corner(closeBtn, RADIUS.control)
    local closeEdge = stroke(closeBtn, WHITE, 0.84)
    hover(closeBtn, "BackgroundTransparency", 1, 0.92)
    hover(closeBtn, "TextColor3", Palette.text2, Palette.text)
    strokeHover(closeBtn, closeEdge, 0.84, 0.5)
    press(closeBtn)
    self.closeBtn = closeBtn

    local mastRule = hairline(mast, 0.86)
    self.mastRule = mastRule

    -- ④ 左列：通道索引 -----------------------------------------------------------------------
    local left = inst("Frame", {
        Name = "Index",
        BackgroundColor3 = Palette.sunken,
        BackgroundTransparency = 0.55,
        BorderSizePixel = 0,
        ClipsDescendants = true,
    }, root)
    self.left = left
    local leftLine = vline(left, 0.9)
    leftLine.Position = UDim2.new(1, -1, 0, 0)
    self.leftLine = leftLine

    local idxHead = inst("Frame", { BackgroundTransparency = 1 }, left)
    self.idxHead = idxHead
    -- 索引列标题不写总数：通道数量由注册表决定，写死必然过时
    local idxTitle = text(idxHead, "channel", "INDEX", Palette.text2)
    idxTitle.Position = UDim2.new(0, SPACE.lg, 0, 0)
    idxTitle.Size = UDim2.new(0, 160, 1, 0)
    self.idxTitle = idxTitle
    local idxRule = hairline(idxHead, 0.9)
    idxRule.Position = UDim2.new(0, 0, 1, -1)

    -- 搜索：只有一条底线，focus 时信号色线从左画出
    local search = inst("Frame", {
        Name = "Search",
        BackgroundTransparency = 1,
    }, left)
    self.searchBoxFrame = search
    local searchLine = inst("Frame", {
        Size = UDim2.new(1, 0, 0, 1),
        Position = UDim2.new(0, 0, 1, -1),
        BackgroundColor3 = WHITE,
        BackgroundTransparency = 0.86,
        BorderSizePixel = 0,
    }, search)
    self.searchLine = searchLine
    local searchDraw = inst("Frame", {
        Size = UDim2.new(0, 0, 0, 2),
        Position = UDim2.new(0, 0, 1, -2),
        BackgroundColor3 = Palette.accent,
        BorderSizePixel = 0,
    }, search)
    self.searchDraw = searchDraw
    self.accentHooks[searchDraw] = function(color) searchDraw.BackgroundColor3 = color end

    local searchHint = text(search, "channel", "/  SEARCH CHANNELS", Palette.text3)
    searchHint.Size = UDim2.new(1, 0, 0, 16)
    self.searchHint = searchHint

    local searchClear = inst("TextButton", {
        Size = UDim2.new(0, 18, 0, 18),
        BackgroundColor3 = WHITE,
        BackgroundTransparency = 1,
        Text = "×",
        Font = Enum.Font.GothamBold,
        TextSize = 13,
        TextColor3 = Palette.text3,
        AutoButtonColor = false,
        BorderSizePixel = 0,
        Visible = false,
    }, search)
    self.searchClear = searchClear
    corner(searchClear, RADIUS.control)

    local searchBox = inst("TextBox", {
        BackgroundTransparency = 1,
        Font = Enum.Font.Gotham,
        TextSize = 12,
        TextColor3 = Palette.text,
        PlaceholderColor3 = Palette.text3,
        PlaceholderText = "",
        Text = "",
        ClearTextOnFocus = false,
        TextXAlignment = Enum.TextXAlignment.Left,
    }, search)
    self.searchBox = searchBox
    searchBox.Focused:Connect(function()
        tw(searchDraw, 0.3, { Size = UDim2.new(1, 0, 0, 2) })
        tw(searchHint, MOTION.fast, { TextTransparency = 1 })
    end)
    searchBox.FocusLost:Connect(function()
        tw(searchDraw, MOTION.base, { Size = UDim2.new(0, 0, 0, 2) })
        if searchBox.Text == "" then
            tw(searchHint, MOTION.base, { TextTransparency = 0 })
        end
    end)
    searchBox:GetPropertyChangedSignal("Text"):Connect(function()
        searchClear.Visible = (searchBox.Text ~= "")
        if searchBox.Text == "" then
            tw(searchHint, MOTION.base, { TextTransparency = 0 })
        else
            searchHint.TextTransparency = 1
        end
        self:Filter(searchBox.Text)
    end)
    searchClear.MouseButton1Click:Connect(function()
        searchBox.Text = ""
        self:Filter("")
    end)

    -- 竖排通道列表（分组）
    local railV = inst("ScrollingFrame", {
        Name = "RailV",
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ScrollBarThickness = 2,
        ScrollBarImageColor3 = Palette.accent,
        ScrollBarImageTransparency = 0.82,
        CanvasSize = UDim2.new(0, 0, 0, 0),
        AutomaticCanvasSize = Enum.AutomaticSize.Y,
        ScrollingDirection = Enum.ScrollingDirection.Y,
        ClipsDescendants = true,
    }, left)
    inst("UIPadding", {
        PaddingLeft = UDim.new(0, 0),
        PaddingRight = UDim.new(0, SPACE.sm),
        PaddingTop = UDim.new(0, SPACE.sm),
        PaddingBottom = UDim.new(0, SPACE.xl),
    }, railV)
    listLayout(railV, 2, false)
    self.railV = railV

    local empty = inst("Frame", {
        Size = UDim2.new(1, 0, 0, 96),
        BackgroundTransparency = 1,
        Visible = false,
        LayoutOrder = 9999,
    }, railV)
    self.emptyState = empty
    local emptyText = text(empty, "caption", "NO SIGNAL", Palette.text2)
    emptyText.Position = UDim2.new(0, SPACE.lg, 0, 26)
    emptyText.Size = UDim2.new(1, -SPACE.lg, 0, 16)
    self.emptyText = emptyText
    local emptyHint = text(empty, "micro", "换个关键词再试", Palette.text3)
    emptyHint.Position = UDim2.new(0, SPACE.lg, 0, 46)
    emptyHint.Size = UDim2.new(1, -SPACE.lg, 0, 14)

    -- 信号矩阵：21 个小方块，启用即点亮（原创的全局状态可视化）
    local mapWrap = inst("Frame", {
        Name = "SignalMap",
        BackgroundTransparency = 1,
    }, left)
    self.mapWrap = mapWrap
    local mapRule = hairline(mapWrap, 0.9)
    mapRule.Position = UDim2.new(0, 0, 0, 0)
    local mapTitle = text(mapWrap, "channel", "SIGNAL MAP", Palette.text3)
    mapTitle.Position = UDim2.new(0, SPACE.lg, 0, 10)
    mapTitle.Size = UDim2.new(0, 160, 0, 14)
    local map = inst("Frame", { BackgroundTransparency = 1 }, mapWrap)
    self.signalMap = map
    gridLayout(map, 14, 14, 6, 6)
    self.mapCells = {}

    -- 窄/中屏时快捷命令落到左列底部
    local quickLeft = inst("Frame", {
        Name = "QuickLeft",
        BackgroundTransparency = 1,
        Visible = false,
    }, left)
    self.quickLeft = quickLeft
    local qRule = hairline(quickLeft, 0.9)
    qRule.Position = UDim2.new(0, 0, 0, 0)
    local qTitle = text(quickLeft, "channel", "QUICK COMMANDS", Palette.text3)
    qTitle.Position = UDim2.new(0, SPACE.lg, 0, 10)
    qTitle.Size = UDim2.new(0, 180, 0, 14)
    local qList = inst("Frame", { BackgroundTransparency = 1 }, quickLeft)
    listLayout(qList, 2, false)
    self.quickLeftList = qList

    -- ⑤ 横向通道带（COMPACT） -----------------------------------------------------------------
    local tabs = inst("Frame", {
        Name = "Tabs",
        BackgroundTransparency = 1,
        Visible = false,
        ClipsDescendants = true,
    }, root)
    self.tabs = tabs
    local tabRule = hairline(tabs, 0.9)
    tabRule.Position = UDim2.new(0, 0, 1, -1)
    local railH = inst("ScrollingFrame", {
        Name = "RailH",
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ScrollBarThickness = 0,
        CanvasSize = UDim2.new(0, 0, 0, 0),
        AutomaticCanvasSize = Enum.AutomaticSize.X,
        ScrollingDirection = Enum.ScrollingDirection.X,
        ClipsDescendants = true,
    }, tabs)
    inst("UIPadding", {
        PaddingLeft = UDim.new(0, SPACE.lg),
        PaddingRight = UDim.new(0, SPACE.lg),
        PaddingTop = UDim.new(0, 8),
        PaddingBottom = UDim.new(0, 8),
    }, railH)
    listLayout(railH, 8, true)
    self.railH = railH

    -- ⑥ 中列：工作区 -------------------------------------------------------------------------
    local stage = inst("Frame", {
        Name = "Workstage",
        BackgroundTransparency = 1,
        ClipsDescendants = true,
    }, root)
    self.stage = stage

    local stageHead = inst("Frame", { BackgroundTransparency = 1 }, stage)
    self.stageHead = stageHead
    local channel = text(stageHead, "channel", "CH 01 / —", Palette.text3)
    channel.Position = UDim2.new(0, SPACE.xl, 0, SPACE.lg)
    channel.Size = UDim2.new(1, -SPACE.xl * 2, 0, 14)
    self.stageChannel = channel
    local channelRule = hairline(stageHead, 0.9)
    channelRule.Position = UDim2.new(0, SPACE.xl, 0, SPACE.lg + 22)
    channelRule.Size = UDim2.new(1, -SPACE.xl * 2, 0, 1)
    self.channelRule = channelRule

    local stageTitle = text(stageHead, "display", "—", Palette.text)
    stageTitle.Position = UDim2.new(0, SPACE.xl, 0, SPACE.lg + 32)
    stageTitle.Size = UDim2.new(1, -SPACE.xl * 2 - 190, 0, 58)
    stageTitle.TextTruncate = Enum.TextTruncate.AtEnd
    self.stageTitle = stageTitle

    local stateChip = inst("Frame", {
        BackgroundColor3 = Palette.accent,
        BackgroundTransparency = 0.86,
        BorderSizePixel = 0,
    }, stageHead)
    corner(stateChip, RADIUS.control)
    self.stateChipBg = stateChip
    self.accentHooks[stateChip] = function(color) stateChip.BackgroundColor3 = color end
    local stateLbl = text(stateChip, "channel", "IDLE", Palette.text)
    stateLbl.Size = UDim2.new(1, 0, 1, 0)
    stateLbl.TextXAlignment = Enum.TextXAlignment.Center
    self.stateChip = stateLbl

    -- 大号分段开关：作用于当前通道
    local bigSwitch = makeSwitch(stageHead, 108, 36)
    self.bigSwitch = bigSwitch

    local stageDesc = text(stageHead, "paneDesc", "", Palette.text2)
    stageDesc.Position = UDim2.new(0, SPACE.xl, 0, SPACE.lg + 96)
    stageDesc.Size = UDim2.new(1, -SPACE.xl * 2, 0, 18)
    stageDesc.TextTruncate = Enum.TextTruncate.AtEnd
    self.stageDesc = stageDesc

    local params = text(stageHead, "channel", "PARAMETERS / 00", Palette.text3)
    params.Position = UDim2.new(0, SPACE.xl, 0, SPACE.lg + 122)
    params.Size = UDim2.new(1, -SPACE.xl * 2, 0, 14)
    self.stageParams = params
    local paramsRule = hairline(stageHead, 0.88)
    paramsRule.Position = UDim2.new(0, SPACE.xl, 0, SPACE.lg + 142)
    paramsRule.Size = UDim2.new(1, -SPACE.xl * 2, 0, 1)
    self.paramsRule = paramsRule

    local paneHost = inst("Frame", {
        Name = "PaneHost",
        BackgroundTransparency = 1,
        ClipsDescendants = true,
    }, stage)
    self.paneHost = paneHost

    -- 幕布：转场时从左扫到右的信号色遮罩
    local wipe = inst("Frame", {
        Name = "Wipe",
        Size = UDim2.new(1, 0, 1, 0),
        Position = UDim2.new(-1, 0, 0, 0),
        BackgroundColor3 = Palette.accent,
        BackgroundTransparency = 0.12,
        BorderSizePixel = 0,
        ZIndex = 20,
        Visible = false,
        Active = false,
    }, stage)
    self.wipe = wipe
    self.accentHooks[wipe] = function(color) wipe.BackgroundColor3 = color end
    local wipeEdge = inst("Frame", {
        Size = UDim2.new(0, 2, 1, 0),
        Position = UDim2.new(1, -2, 0, 0),
        BackgroundColor3 = Palette.text,
        BorderSizePixel = 0,
        ZIndex = 21,
        Active = false,
    }, wipe)
    self.wipeEdge = wipeEdge

    -- ⑦ 右列：遥测 ---------------------------------------------------------------------------
    local right = inst("Frame", {
        Name = "Telemetry",
        BackgroundColor3 = Palette.sunken,
        BackgroundTransparency = 0.55,
        BorderSizePixel = 0,
        ClipsDescendants = true,
    }, root)
    self.right = right
    local rightLine = vline(right, 0.9)
    rightLine.Position = UDim2.new(0, 0, 0, 0)

    local teleTitle = text(right, "channel", "TELEMETRY", Palette.text3)
    teleTitle.Position = UDim2.new(0, SPACE.lg, 0, SPACE.lg)
    teleTitle.Size = UDim2.new(0, 160, 0, 14)
    local teleRule = hairline(right, 0.9)
    teleRule.Position = UDim2.new(0, SPACE.lg, 0, SPACE.lg + 22)
    teleRule.Size = UDim2.new(1, -SPACE.lg - SPACE.md, 0, 1)

    local bigNum = mono(right, "readBig", "00", Palette.text)
    bigNum.Font = Enum.Font.GothamBlack
    bigNum.Position = UDim2.new(0, SPACE.lg, 0, SPACE.lg + 34)
    bigNum.Size = UDim2.new(0, 120, 0, 56)
    self.bigNum = bigNum
    local bigNumCap = text(right, "micro", "CHANNELS ACTIVE / —", Palette.text3)
    bigNumCap.Position = UDim2.new(0, SPACE.lg, 0, SPACE.lg + 88)
    bigNumCap.Size = UDim2.new(1, -SPACE.lg, 0, 14)
    self.bigNumCap = bigNumCap

    -- 竖向 18 格进度
    local vertTrack = inst("Frame", {
        BackgroundColor3 = WHITE,
        BackgroundTransparency = 0.9,
        BorderSizePixel = 0,
    }, right)
    self.vertTrack = vertTrack
    local vertFill = inst("Frame", {
        AnchorPoint = Vector2.new(0, 1),
        Position = UDim2.new(0, 0, 1, 0),
        Size = UDim2.new(1, 0, 0, 0),
        BackgroundColor3 = Palette.accent,
        BorderSizePixel = 0,
    }, vertTrack)
    self.vertFill = vertFill
    self.accentHooks[vertFill] = function(color) vertFill.BackgroundColor3 = color end

    local quickTitle = text(right, "channel", "QUICK COMMANDS", Palette.text3)
    quickTitle.Position = UDim2.new(0, SPACE.lg, 0, 224)
    quickTitle.Size = UDim2.new(0, 180, 0, 14)
    self.quickTitle = quickTitle
    local quickBar = inst("Frame", { BackgroundTransparency = 1 }, right)
    listLayout(quickBar, 2, false)
    self.quickBar = quickBar

    local allTitle = text(right, "channel", "MASTER", Palette.text3)
    allTitle.Position = UDim2.new(0, SPACE.lg, 0, 344)
    allTitle.Size = UDim2.new(0, 180, 0, 14)
    self.allTitle = allTitle
    local allBtn = inst("TextButton", {
        Size = UDim2.new(1, -SPACE.lg - SPACE.md, 0, 38),
        BackgroundColor3 = WHITE,
        BackgroundTransparency = 0.96,
        Text = "",
        AutoButtonColor = false,
        BorderSizePixel = 0,
    }, right)
    corner(allBtn, RADIUS.control)
    self.allBtn = allBtn
    local allEdge = stroke(allBtn, WHITE, 0.86)
    local allLbl = text(allBtn, "channel", "TOGGLE ALL CHANNELS", Palette.text2)
    allLbl.Position = UDim2.new(0, SPACE.md, 0, 0)
    allLbl.Size = UDim2.new(1, -SPACE.md * 2, 1, 0)
    allLbl.TextXAlignment = Enum.TextXAlignment.Center
    self.allLbl = allLbl
    hover(allBtn, "BackgroundTransparency", 0.96, 0.9)
    strokeHover(allBtn, allEdge, 0.86, 0.5)
    press(allBtn)
    allBtn.MouseButton1Click:Connect(function()
        ripple(allBtn, self.accent)
        local allOn = true
        for _, s in ipairs(self.sections) do
            if not s.on then allOn = false break end
        end
        if self.onAllToggle then pcall(self.onAllToggle, not allOn) end
    end)

    local sysTitle = text(right, "channel", "SYSTEM", Palette.text3)
    sysTitle.Position = UDim2.new(0, SPACE.lg, 0, 416)
    sysTitle.Size = UDim2.new(0, 180, 0, 14)
    self.sysTitle = sysTitle
    local sysLbl = mono(right, "micro", "END  全部停用\n/    聚焦搜索\nESC  隐藏面板", Palette.text3)
    sysLbl.Position = UDim2.new(0, SPACE.lg, 0, 430)
    sysLbl.Size = UDim2.new(1, -SPACE.lg, 0, 60)
    sysLbl.TextWrapped = true
    sysLbl.TextYAlignment = Enum.TextYAlignment.Top
    self.sysLbl = sysLbl

    -- ⑧ 底部磁带 -----------------------------------------------------------------------------
    local tape = inst("Frame", {
        Name = "Tape",
        BackgroundColor3 = Palette.surface,
        BorderSizePixel = 0,
        ClipsDescendants = true,
    }, root)
    self.tape = tape
    local tapeRule = hairline(tape, 0.88)
    tapeRule.Position = UDim2.new(0, 0, 0, 0)

    local tapeDot = inst("Frame", {
        Size = UDim2.new(0, 5, 0, 5),
        BackgroundColor3 = Palette.accent,
        BorderSizePixel = 0,
    }, tape)
    corner(tapeDot, 2.5)
    self.tapeDot = tapeDot
    self.accentHooks[tapeDot] = function(color) tapeDot.BackgroundColor3 = color end

    local tapeStatus = text(tape, "tape", "READY", Palette.text2)
    self.tapeStatus = tapeStatus

    local marqueeClip = inst("Frame", {
        BackgroundTransparency = 1,
        ClipsDescendants = true,
    }, tape)
    self.marqueeClip = marqueeClip
    local marquee = text(marqueeClip, "tape", "ONYX / SIGNAL CONTROL DECK   ·   ", Palette.text3)
    marquee.Size = UDim2.new(0, 0, 1, 0)
    marquee.AutomaticSize = Enum.AutomaticSize.X
    marquee.TextXAlignment = Enum.TextXAlignment.Left
    self.marquee = marquee

    local tapeRight = mono(tape, "micro", "ONYX / SIGNAL  " .. tostring(VERSION), Palette.text3)
    tapeRight.TextXAlignment = Enum.TextXAlignment.Right
    self.tapeRight = tapeRight

    local tapeCounter = mono(tape, "micro", "00/18", Palette.text2)
    tapeCounter.TextXAlignment = Enum.TextXAlignment.Right
    self.tapeCounter = tapeCounter

    local tapeQuick = inst("Frame", { BackgroundTransparency = 1 }, tape)
    listLayout(tapeQuick, 6, true)
    self.tapeQuick = tapeQuick

    local tapeTrack = inst("Frame", {
        Size = UDim2.new(1, 0, 0, 2),
        Position = UDim2.new(0, 0, 1, -2),
        BackgroundColor3 = WHITE,
        BackgroundTransparency = 0.92,
        BorderSizePixel = 0,
    }, tape)
    local tapeFill = inst("Frame", {
        Size = UDim2.new(0, 0, 1, 0),
        BackgroundColor3 = Palette.accent,
        BorderSizePixel = 0,
    }, tapeTrack)
    self.tapeFill = tapeFill
    self.accentHooks[tapeFill] = function(color) tapeFill.BackgroundColor3 = color end

    -- ⑨ 交互绑定 -----------------------------------------------------------------------------
    -- 拖动：按住刊头空白处
    local dragging, dragStart, startPos, dragMoved = false, nil, nil, false
    local function moveDrag(inp)
        local d = inp.Position - dragStart
        if not dragMoved then
            if math.abs(d.X) < 4 and math.abs(d.Y) < 4 then return end
            dragMoved = true
        end
        root.Position = UDim2.new(0.5, startPos.X.Offset + d.X, 0.5, startPos.Y.Offset + d.Y)
        self:ClampPosition()
    end
    mast.InputBegan:Connect(function(inp)
        if inp.UserInputType == Enum.UserInputType.MouseButton1
            or inp.UserInputType == Enum.UserInputType.Touch then
            dragging, dragMoved, dragStart, startPos = true, false, inp.Position, root.Position
        end
    end)
    on(UserInputService.InputChanged, function(inp)
        if dragging and (inp.UserInputType == Enum.UserInputType.MouseMovement
            or inp.UserInputType == Enum.UserInputType.Touch) then
            moveDrag(inp)
        end
    end)
    on(UserInputService.InputEnded, function(inp)
        if inp.UserInputType == Enum.UserInputType.MouseButton1
            or inp.UserInputType == Enum.UserInputType.Touch then
            if dragging then dragging = false self:ClampPosition() end
        end
    end)

    -- 指针光晕跟随
    if hoverEnabled() then
        on(UserInputService.InputChanged, function(inp)
            if inp.UserInputType ~= Enum.UserInputType.MouseMovement then return end
            if not self.root or not self.root.Parent then return end
            local abs = self.root.AbsolutePosition
            local s = self.uiScale or 1
            local x = (inp.Position.X - abs.X) / math.max(s, 0.01)
            local y = (inp.Position.Y - abs.Y) / math.max(s, 0.01)
            for _, h in ipairs(self.halo) do
                h.Position = UDim2.new(0, x, 0, y)
            end
        end)
    end

    -- 大号分段开关：切换当前通道
    bigSwitch.button.MouseButton1Click:Connect(function()
        local sec = self.current
        ripple(bigSwitch.button, self.accent)
        if sec and sec.__toggle then
            local ok, err = pcall(sec.__toggle, not sec.on)
            if not ok then Log.error("切换「" .. tostring(sec.title) .. "」失败: " .. tostring(err)) end
        end
    end)

    -- 关闭 → 收起成一枚「信号标牌」
    --   · 双层错位轮廓 + 全圆胶囊，不再是方框；胶囊上只留 Onyx 字标，一个说明字都不写。
    --   · 点一下打开、按住 2 秒退出：靠底部时间线走满和呼吸灯表达，不靠文字。
    local function showExitPill()
        local pp = LocalPlayer:FindFirstChild("PlayerGui")
        if not pp then return end
        -- 退场胶囊是延迟销毁的，快速「打开 → 收起」会撞上上一枚还没消失的标牌；
        -- 按自己的标记兜底清一遍（不按名字，避免误伤别的脚本的同名胶囊）。
        if self.exitPillGui and self.exitPillGui.Parent then self.exitPillGui:Destroy() end
        for _, old in ipairs(pp:GetChildren()) do
            if old:GetAttribute("OnyxPillOwner") == "SIGNAL" then
                pcall(function() old:Destroy() end)
            end
        end
        local vp = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize
        local dpi = math.clamp((vp and math.min(vp.X, vp.Y) or 720) / 720, 0.8, 1.35)
        local touchOnly = UserInputService.TouchEnabled and not UserInputService.MouseEnabled
        -- 收起态是常驻在画面上的：宁可小到不抢视线，也不做显眼的大标牌。
        -- 面积约为上一版的 1/3，并从画面正中挪走，避开准星与视野中心。
        -- 位置原则：贴住左侧屏幕边缘，落在 Roblox 原生组件的下方空白带。
        -- 桌面 1920×1080：y 0~57 原生菜单条，y 58~158 空白带，y 160+ BABFT 物品格。
        -- 手机端不一样：顶部菜单 + 刘海安全区更高，且随机型变化，固定 46*dpi 会正好
        -- 压在原生按钮上。GetGuiInset() 的第一个返回值就是「左上角被系统 UI 占用的
        -- 像素高度」，胶囊用 IgnoreGuiInset=true（物理 0,0 起算），所以手动补上这段。
        -- 读不到就用保守下移值兜底，保证任何机型都不会压回原生组件上。
        local LEFT = math.floor(6 * dpi + 0.5)
        local W = math.floor(88 * dpi + 0.5)
        local H = math.floor(30 * dpi + 0.5)
        local TOP
        if touchOnly then
            local insetY = 0
            pcall(function()
                local tl = game:GetService("GuiService"):GetGuiInset()
                if tl and tl.Y then insetY = tl.Y end
            end)
            TOP = math.floor(math.max(insetY + 12 * dpi, 104 * dpi) + 0.5)
        else
            TOP = math.floor(46 * dpi + 0.5)
        end
        local CY = TOP + H / 2
        local rad = math.floor(H / 2)
        local accent = self.accent or Palette.accent

        local pillGui = inst("ScreenGui", {
            Name = "OnyxPill",
            ResetOnSpawn = false,
            IgnoreGuiInset = true,
            DisplayOrder = 1001,
            ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
        }, pp)
        pillGui:SetAttribute("OnyxPillOwner", "SIGNAL")
        self.exitPillGui = pillGui

        -- 透明命中层：所有视觉件都是它不拦指针的子级
        local pill = inst("TextButton", {
            AnchorPoint = Vector2.new(0, 0.5),
            Position = UDim2.new(0, LEFT, 0, CY - 10),
            Size = UDim2.new(0, W, 0, H),
            BackgroundTransparency = 1,
            Text = "",
            AutoButtonColor = false,
            BorderSizePixel = 0,
            ZIndex = 20,
        }, pillGui)

        -- ① 错位影层：右下偏 4px 的第二道轮廓（套印 / 信号回波），不用阴影不用发光
        local echo = inst("Frame", {
            Name = "Echo",
            Size = UDim2.new(1, 0, 1, 0),
            Position = UDim2.new(0, 0, 0, 0),
            BackgroundColor3 = Palette.bg,
            BackgroundTransparency = 0.5,
            BorderSizePixel = 0,
            ZIndex = 1,
            Active = false,
        }, pill)
        corner(echo, rad)
        local echoEdge = stroke(echo, accent, 0.5, 1)

        -- ② 主体：全圆胶囊，墨黑底 + 1px 细线
        local shell = inst("Frame", {
            Name = "Shell",
            Size = UDim2.new(1, 0, 1, 0),
            BackgroundColor3 = Palette.sunken,
            BackgroundTransparency = 0.06,
            BorderSizePixel = 0,
            ZIndex = 2,
            Active = false,
        }, pill)
        corner(shell, rad)
        local shellEdge = stroke(shell, WHITE, 0.82, 1)

        -- ③ 信号强度刻度：三根渐高的 2px 短线，最高一根常亮
        local bars = {}
        for i = 1, 3 do
            local bh = math.floor((4 + i * 2.5) * dpi + 0.5)
            bars[i] = inst("Frame", {
                Name = "Signal" .. i,
                Position = UDim2.new(0, (9 + (i - 1) * 4) * dpi, 0.5, -bh / 2 - 1 * dpi),
                Size = UDim2.new(0, 2, 0, bh),
                BackgroundColor3 = (i == 3) and accent or Palette.text3,
                BackgroundTransparency = (i == 3) and 0 or 0.35,
                BorderSizePixel = 0,
                ZIndex = 4,
                Active = false,
            }, pill)
        end

        -- ④ 字标：胶囊上唯一的文字 —— Ony(骨白) + x(信号色)
        local wordSize = math.floor(13 * dpi + 0.5)
        local wordX = 25 * dpi
        local wordY = math.floor((H - wordSize - 4) / 2)
        local ony = text(pill, "channel", "Ony", Palette.text)
        ony.Font = Enum.Font.GothamBlack
        ony.TextSize = wordSize
        ony.Position = UDim2.new(0, wordX, 0, wordY)
        ony.Size = UDim2.new(0, 60 * dpi, 0, wordSize + 4)
        ony.TextTruncate = Enum.TextTruncate.None
        ony.ZIndex = 5
        ony.Active = false
        local onyW = wordSize * 1.85
        pcall(function()
            onyW = TextService:GetTextSize("Ony", wordSize, Enum.Font.GothamBlack, Vector2.new(200, 80)).X
        end)
        local ex = text(pill, "channel", "x", accent)
        ex.Font = Enum.Font.GothamBlack
        ex.TextSize = wordSize
        ex.TextColor3 = accent
        ex.Position = UDim2.new(0, wordX + onyW, 0, wordY)
        ex.Size = UDim2.new(0, 16 * dpi, 0, wordSize + 4)
        ex.TextTruncate = Enum.TextTruncate.None
        ex.ZIndex = 5
        ex.Active = false

        -- ⑤ 右端呼吸灯
        local led = inst("Frame", {
            Name = "Led",
            Position = UDim2.new(1, -10 * dpi, 0.5, -2 * dpi),
            Size = UDim2.new(0, 4 * dpi, 0, 4 * dpi),
            BackgroundColor3 = accent,
            BackgroundTransparency = 0.3,
            BorderSizePixel = 0,
            ZIndex = 5,
            Active = false,
        }, pill)
        corner(led, 2 * dpi)

        -- ⑥ 长按时间线：底部 2px 轨道，按住两秒走满即退出
        local track = inst("Frame", {
            Name = "HoldTrack",
            Position = UDim2.new(0, 9 * dpi, 1, -5 * dpi),
            Size = UDim2.new(1, -18 * dpi, 0, 2),
            BackgroundColor3 = Palette.raised,
            BackgroundTransparency = 0.3,
            BorderSizePixel = 0,
            ZIndex = 5,
            Active = false,
        }, pill)
        local fill = inst("Frame", {
            Name = "HoldFill",
            Size = UDim2.new(0, 0, 1, 0),
            BackgroundColor3 = accent,
            BorderSizePixel = 0,
            ZIndex = 6,
            Active = false,
        }, track)

        -- 入场：整枚落下，影层从重合滑到错位（一次「套印对齐」）
        tw(pill, 0.42, { Position = UDim2.new(0, LEFT, 0, CY) }, MOTION.back)
        tw(echo, 0.5, { Position = UDim2.new(0, 2.5 * dpi, 0, 2.5 * dpi) }, MOTION.expo)
        shell.BackgroundTransparency = 1
        echo.BackgroundTransparency = 1
        tw(shell, 0.32, { BackgroundTransparency = 0.06 })
        tw(echo, 0.32, { BackgroundTransparency = 0.5 })

        -- 常驻呼吸灯：标牌是「活着」的，不是死方框
        task.spawn(function()
            while pill.Parent do
                tw(led, 1.15, { BackgroundTransparency = 0.02 }, MOTION.sine)
                task.wait(1.2)
                if not pill.Parent then break end
                tw(led, 1.15, { BackgroundTransparency = 0.55 }, MOTION.sine)
                task.wait(1.2)
            end
        end)

        -- 悬停：上浮 + 影层拉开 + 三根刻度错峰点亮
        if hoverEnabled() then
            pill.MouseEnter:Connect(function()
                tw(pill, MOTION.base, { Position = UDim2.new(0, LEFT, 0, CY - 2) })
                tw(echo, MOTION.base, { Position = UDim2.new(0, 4 * dpi, 0, 4 * dpi) })
                tw(shellEdge, MOTION.fast, { Transparency = 0.6 })
                tw(echoEdge, MOTION.fast, { Transparency = 0.28 })
                for i = 1, 3 do
                    task.delay(i * 0.04, function()
                        if bars[i] and bars[i].Parent then
                            tw(bars[i], 0.16, { BackgroundTransparency = 0 })
                        end
                    end)
                end
            end)
            pill.MouseLeave:Connect(function()
                tw(pill, MOTION.base, { Position = UDim2.new(0, LEFT, 0, CY) })
                tw(echo, MOTION.base, { Position = UDim2.new(0, 2.5 * dpi, 0, 2.5 * dpi) })
                tw(shellEdge, MOTION.fast, { Transparency = 0.82 })
                tw(echoEdge, MOTION.fast, { Transparency = 0.5 })
                for i = 1, 2 do
                    if bars[i] and bars[i].Parent then
                        tw(bars[i], 0.2, { BackgroundTransparency = 0.35 })
                    end
                end
            end)
        end

        -- 打开只走「点击」主通道：Activated 是鼠标 / 触摸 / 手柄统一的事件，
        -- 不会像旧版的 InputBegan→InputEnded 配对那样被手机端的手指微移吞掉。
        -- 长按只负责「按住 2 秒退出」，不再兼管打开。
        local holding, startedAt, longFired, opened = false, 0, false, false
        local function cancel()
            holding = false
            if fill.Parent then tw(fill, 0.18, { Size = UDim2.new(0, 0, 1, 0) }) end
        end
        local function openPanel()
            if opened or longFired then return end
            opened = true
            cancel()
            -- 退场动画由 SetOpen(true) 统一接管，这里不直接 Destroy
            self:SetOpen(true)
        end
        pill.Activated:Connect(openPanel)
        pill.MouseButton1Click:Connect(openPanel)   -- 兜底：部分执行器不派发 Activated
        pill.TouchTap:Connect(openPanel)            -- 兜底：纯触摸环境

        local function beginHold(inp)
            local t = inp.UserInputType
            if t ~= Enum.UserInputType.MouseButton1 and t ~= Enum.UserInputType.Touch then return end
            if holding or opened or longFired then return end
            holding, startedAt = true, os.clock()
            task.spawn(function()
                while holding and pill.Parent and not opened do
                    local e = os.clock() - startedAt
                    fill.Size = UDim2.new(math.min(e / 2, 1), 0, 1, 0)
                    if e >= 2 then
                        longFired = true
                        cancel()
                        if self.pillEndConn then
                            pcall(function() self.pillEndConn:Disconnect() end)
                            self.pillEndConn = nil
                        end
                        if _G.Onyx and _G.Onyx.unload then _G.Onyx.unload() end
                        break
                    end
                    task.wait()
                end
            end)
        end
        local function endHold(inp)
            local t = inp.UserInputType
            if t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch then cancel() end
        end
        pill.InputBegan:Connect(beginHold)
        pill.InputEnded:Connect(endHold)

        -- 手指滑出按钮时按钮本身收不到 InputEnded；用全局输入结束兜底，
        -- 否则 holding 一直为真，2 秒后会被误判成长按并卸载整个脚本。
        if self.pillEndConn then pcall(function() self.pillEndConn:Disconnect() end) end
        self.pillEndConn = UserInputService.InputEnded:Connect(function(inp)
            if holding then endHold(inp) end
        end)

        -- MouseLeave 只在鼠标设备上取消长按：触摸时手指微移会误触发，绝不能接
        if hoverEnabled() then
            pill.MouseLeave:Connect(function() if holding then cancel() end end)
        end

        -- 供打开时播放退场用：直接持有引用，不依赖 FindFirstChildOfClass
        self.pillRef = pill
        self.pillFadeFrames = { echo, shell, led, track, fill, bars[1], bars[2], bars[3] }
        self.pillFadeTexts = { ony, ex }
        self.pillFadeStrokes = { echoEdge, shellEdge }
    end

    -- 收起：版面合拢成一条扫描线 + 轻微缩退，胶囊同时落下淡入；动画走完才禁用 gui。
    local function collapse(withNotify)
        if not self.open then return end
        self:SetOpen(false)
        showExitPill()
        if withNotify then
            Notify.push("面板已收起 · 点 Onyx 打开，按住 2 秒退出", "info")
        end
    end
    closeBtn.MouseButton1Click:Connect(function() collapse(true) end)

    Keys.bind("Slash", function()
        if self.open and searchBox and searchBox.Parent then
            pcall(function() searchBox:CaptureFocus() end)
        end
    end, "聚焦通道搜索")
    Keys.bind("Escape", function() collapse(false) end, "隐藏面板")

    -- ⑩ 环境动效 -----------------------------------------------------------------------------
    --   循环做成常驻：以前条件里带 self.open，收起一次就永久退出，重新打开后
    --   时钟、呼吸灯、扫光、字幕、标尺播放头全是静止的，观感非常「死」。
    --   现在关闭时只跳过更新（0.2s 轻轮询），打开即恢复，不必重启整套循环。
    task.spawn(function()
        while isAlive() and self.clockLbl and self.clockLbl.Parent do
            if self.open then self.clockLbl.Text = os.date("%H:%M:%S") end
            task.wait(1)
        end
    end)
    task.spawn(function()
        while isAlive() and self.liveDot and self.liveDot.Parent do
            if self.open then
                tw(self.liveDot, 0.8, { BackgroundTransparency = 0.1 })
                task.wait(0.9)
                tw(self.liveDot, 0.8, { BackgroundTransparency = 0.72 })
                task.wait(0.9)
            else
                task.wait(0.2)
            end
        end
    end)
    task.spawn(function()
        while isAlive() and self.sweep and self.sweep.Parent do
            if self.open then
                self.sweep.Position = UDim2.new(0, -260, 0, 0)
                tw(self.sweep, 14, { Position = UDim2.new(1, 0, 0, 0) }, MOTION.linear)
                task.wait(14.2)
            else
                task.wait(0.2)
            end
        end
    end)
    task.spawn(function()
        while isAlive() and self.marquee and self.marquee.Parent do
            if self.open then
                self.marquee.Position = UDim2.new(1, 0, 0, 0)
                tw(self.marquee, 16, { Position = UDim2.new(-1, 0, 0, 0) }, MOTION.linear)
                task.wait(16.2)
            else
                task.wait(0.2)
            end
        end
    end)
    task.spawn(function()
        while isAlive() and self.rulerPlayhead and self.rulerPlayhead.Parent do
            if self.open then
                self.rulerPlayhead.Position = UDim2.new(0, 0, 0, 6)
                tw(self.rulerPlayhead, 24, { Position = UDim2.new(1, -2, 0, 6) }, MOTION.linear)
                task.wait(24.4)
            else
                task.wait(0.2)
            end
        end
    end)

    self:BindViewport()
    self:Relayout()

    -- 入场：与之后每次「点胶囊打开」共用同一套转场，避免载入之后变成硬切
    task.spawn(function()
        if not isAlive() then return end
        self:_Entrance()
    end)

    return self
end

-- 7.2 窗口与自适应 -----------------------------------------------------------------------------
function UIKit:UpdateShadow(animate)
    -- 本设计不用投影，改由压暗层 + 指针光晕建立纵深；保留方法以兼容调用时序。
end

function UIKit:BindViewport()
    local bound
    local function bind()
        if bound then pcall(function() bound:Disconnect() end) bound = nil end
        local cam = workspace.CurrentCamera
        if cam then
            bound = on(cam:GetPropertyChangedSignal("ViewportSize"), function() self:Relayout() end)
        end
    end
    bind()
    on(workspace:GetPropertyChangedSignal("CurrentCamera"), function()
        task.delay(0.2, function()
            if isAlive() then bind() self:Relayout() end
        end)
    end)
end

function UIKit:ApplySize(animate)
    local w, h = self.winW or STAGE_W, self.winH or STAGE_H
    local target = UDim2.new(0, w, 0, h)
    if animate then
        tw(self.root, MOTION.base, { Size = target })
    else
        self.root.Size = target
    end
end

function UIKit:ApplyLayoutMode()
    local w, h = self.winW, self.winH
    local mode = self.mode
    local compact = (mode == "COMPACT")
    local mastH = (mode == "WIDE") and MAST_H or ((mode == "MID") and MAST_H_MID or MAST_H_COMPACT)
    local tapeH = (mode == "WIDE") and TAPE_H or ((mode == "MID") and TAPE_H_MID or TAPE_H_COMPACT)
    local bodyH = math.max(180, h - mastH - tapeH)
    self.mastH, self.tapeH, self.bodyH = mastH, tapeH, bodyH

    place(self.mast, 0, 0, w, mastH)
    place(self.tape, 0, h - tapeH, w, tapeH)

    -- ① 刊头：ONY 骨白 + X 信号色，按实测字宽精确拼合
    local wordSize = compact and 40 or 64
    local baseX = compact and SPACE.lg or SPACE.xl
    local wordY = compact and 6 or 8
    local wordH = compact and 48 or 74
    self.wordmark.Text = "ONY"
    self.wordmark.TextSize = wordSize
    self.wordmark.Position = UDim2.new(0, baseX, 0, wordY)
    self.wordmark.Size = UDim2.new(0, 300, 0, wordH)
    local onyW = wordSize * 2.35
    pcall(function()
        onyW = TextService:GetTextSize("ONY", wordSize, Enum.Font.GothamBlack, Vector2.new(1000, 200)).X
    end)
    self.accentX.Text = "X"
    self.accentX.TextSize = wordSize
    self.accentX.Position = UDim2.new(0, baseX + onyW, 0, wordY)
    self.accentX.Size = UDim2.new(0, 90, 0, wordH)
    self.subline.Position = UDim2.new(0, baseX + 2, 0, compact and 52 or 76)
    self.subline.Size = UDim2.new(0, compact and 300 or 400, 0, 16)
    self.accentMark.Position = UDim2.new(0, baseX + 2, 0, compact and 58 or 96)
    self.accentMark.Size = UDim2.new(0, compact and 112 or 232, 0, 3)
    local clockX = math.floor(w * 0.56)
    place(self.mRule, clockX, compact and 18 or 28, 1, compact and 36 or 48)
    place(self.clockLbl, clockX + 16, compact and 18 or 28, 92, 22)
    place(self.liveDot, clockX + 116, compact and 26 or 36, 6, 6)
    place(self.liveLbl, clockX + 128, compact and 18 or 28, 40, 22)
    -- 收在外框圆角安全线以内（y >= 20 / 右边留 16），否则紧凑档右上角会被裁掉一角
    place(self.closeBtn, w - 48, 24, 32, 32)
    place(self.mastRule, 0, mastH - 1, w, 1)

    -- 时间标尺：只在宽屏出现，收在字标与实时读数之间；播放头 24s 横扫
    local rulerX = math.floor(w * 0.26)
    local rulerW = math.max(120, math.min(math.floor(w * 0.30), clockX - rulerX - 28))
    place(self.ruler, rulerX, 20, rulerW, 56)
    self.ruler.Visible = (mode == "WIDE")
    if mode == "WIDE" then
        place(self.rulerLbl, 0, 0, rulerW, 14)
        place(self.rulerBase, 0, 40, rulerW, 1)
        for _, t in ipairs(self.rulerTicks) do
            local th = t.major and 16 or 8
            place(t.node, math.floor(rulerW * t.at), 40 - th, 1, th)
        end
        place(self.rulerPlayhead, 0, 6, 2, 34)
    end

    -- ② 磁带：宽屏走滚动字幕，中/窄屏换成快捷命令 + 启用计数
    place(self.tapeDot, SPACE.lg, tapeH / 2 - 2.5, 5, 5)
    self.marqueeClip.Visible = (mode == "WIDE")
    self.tapeRight.Visible = (mode == "WIDE")
    self.tapeQuick.Visible = (mode ~= "WIDE")
    self.tapeCounter.Visible = (mode ~= "WIDE") and (w >= 520)
    if mode == "WIDE" then
        place(self.tapeStatus, SPACE.lg + 14, 0, math.floor(w * 0.34), tapeH)
        place(self.marqueeClip, math.floor(w * 0.34), 0, math.floor(w * 0.22), tapeH)
        place(self.tapeRight, w - 200, 0, 190, tapeH)
    elseif mode == "MID" then
        place(self.tapeStatus, SPACE.lg + 14, 0, math.floor(w * 0.28), tapeH)
        place(self.tapeQuick, math.floor(w * 0.30), 6, 240, tapeH - 12)
        place(self.tapeCounter, w - 140, 0, 54, tapeH)
    else
        place(self.tapeStatus, SPACE.lg + 14, 0, math.floor(w * 0.20), tapeH)
        local qx = math.max(96, math.min(math.floor(w * 0.30), 180))
        place(self.tapeQuick, qx, 6, 228, tapeH - 12)
        place(self.tapeCounter, w - 140, 0, 54, tapeH)
    end

    -- ③ 主体三档排布：几何全部由逻辑尺寸直接算，不读 AbsoluteSize（避免延迟一帧）
    local leftW = (mode == "WIDE") and COL_L or COL_L_MID
    local rightW = (mode == "WIDE") and COL_R or 0
    local stageW = w
    local stageH = bodyH
    self.left.Visible = (mode ~= "COMPACT")
    self.right.Visible = (mode == "WIDE")
    self.tabs.Visible = compact
    self.quickLeft.Visible = false
    self.quickBar.Visible = (mode == "WIDE")

    local searchW, searchH, searchY
    if mode == "WIDE" then
        stageW = w - leftW - rightW
        place(self.left, 0, mastH, leftW, bodyH)
        place(self.right, w - rightW, mastH, rightW, bodyH)
        place(self.stage, leftW, mastH, stageW, bodyH)
        self.searchBoxFrame.Parent = self.left
        searchW, searchH, searchY = leftW - SPACE.lg - SPACE.md, 32, 52
    elseif mode == "MID" then
        stageW = w - leftW
        place(self.left, 0, mastH, leftW, bodyH)
        place(self.stage, leftW, mastH, stageW, bodyH)
        self.searchBoxFrame.Parent = self.left
        searchW, searchH, searchY = leftW - SPACE.lg - SPACE.md, 32, 52
    else
        stageW = w
        stageH = math.max(120, bodyH - 96)
        place(self.tabs, 0, mastH, w, 96)
        place(self.railH, 0, 42, w, 54)
        place(self.stage, 0, mastH + 96, w, stageH)
        self.searchBoxFrame.Parent = self.tabs
        searchW, searchH, searchY = w - SPACE.lg * 2, 34, 2
    end
    self.stageW, self.stageH = stageW, stageH

    if not compact then
        place(self.idxHead, 0, 0, leftW, 40)
        local mapH = (mode == "WIDE") and 118 or 96
        place(self.railV, 0, 96, leftW, math.max(80, bodyH - 96 - mapH))
        place(self.mapWrap, 0, bodyH - mapH, leftW, mapH)
        place(self.signalMap, SPACE.lg, 32, leftW - SPACE.lg - SPACE.md, mapH - 40)
    end
    place(self.searchBoxFrame, SPACE.lg, searchY, searchW, searchH)
    place(self.searchBox, 0, 0, searchW, searchH)
    place(self.searchHint, 0, 0, searchW, searchH)
    place(self.searchClear, searchW - 20, 7, 18, 18)

    -- ④ 工作区头部：大标题 + 状态徽标 + 分段总开关
    local pad = compact and SPACE.lg or SPACE.xl
    local headH = compact and 152 or 178
    place(self.stageHead, 0, 0, stageW, headH)
    self.stageTitle.TextSize = compact and 34 or 48
    place(self.stageChannel, pad, compact and 12 or SPACE.lg, stageW - pad * 2, 14)
    place(self.channelRule, pad, compact and 34 or SPACE.lg + 22, stageW - pad * 2, 1)
    place(self.stageTitle, pad, compact and 42 or SPACE.lg + 32,
        math.max(100, stageW - pad * 2 - 200), compact and 44 or 58)
    place(self.stateChipBg, math.max(pad, stageW - pad - 188), compact and 48 or SPACE.lg + 42, 62, 22)
    place(self.bigSwitch.holder, math.max(pad, stageW - pad - 116), compact and 42 or SPACE.lg + 32, 116, 44)
    place(self.stageDesc, pad, compact and 92 or SPACE.lg + 96, stageW - pad * 2, 18)
    place(self.stageParams, pad, compact and 114 or SPACE.lg + 122, stageW - pad * 2, 14)
    place(self.paramsRule, pad, compact and 134 or SPACE.lg + 142, stageW - pad * 2, 1)
    place(self.paneHost, 0, headH, stageW, math.max(60, stageH - headH))
    place(self.wipe, 0, 0, stageW, stageH)

    -- ⑤ 遥测列内部
    if mode == "WIDE" then
        place(self.bigNum, SPACE.lg, SPACE.lg + 34, 120, 56)
        place(self.bigNumCap, SPACE.lg, SPACE.lg + 88, rightW - SPACE.lg, 14)
        place(self.vertTrack, rightW - SPACE.lg - 8, SPACE.lg + 34, 6, 170)
        place(self.quickTitle, SPACE.lg, 220, 180, 14)
        place(self.quickBar, SPACE.lg, 242, rightW - SPACE.lg - SPACE.md, 100)
        place(self.allTitle, SPACE.lg, 352, 180, 14)
        place(self.allBtn, SPACE.lg, 372, rightW - SPACE.lg - SPACE.md, 38)
        place(self.sysTitle, SPACE.lg, 416, 180, 14)
        place(self.sysLbl, SPACE.lg, 436, rightW - SPACE.lg, 60)
    end
end

function UIKit:Relayout()
    local vx, vy = viewportSize()
    local availW = math.max(320, vx - 40)
    local availH = math.max(240, vy - 108)   -- 上方留给状态条，下方留给通知日志
    -- 只按可用高度定缩放：宽度不足时「收窄版面」而不是整体等比缩小，
    -- 否则逻辑宽度永远贴近 1180，三档断点形同虚设。
    local scale = math.min(1, availH / STAGE_H)
    scale = math.max(scale, MIN_SCALE)
    local w = math.min(STAGE_W, math.floor(availW / scale + 0.5))
    local h = math.min(STAGE_H, math.floor(availH / scale + 0.5))
    self.winW, self.winH, self.uiScale = w, h, scale
    -- 断点同时看逻辑宽度与屏幕上真实占用的像素：高分屏小窗口不该硬塞三列
    local effW = w * scale
    if w >= WIDE_AT and effW >= 1000 then
        self.mode = "WIDE"
    elseif w >= MID_AT and effW >= 560 then
        self.mode = "MID"
    else
        self.mode = "COMPACT"
    end
    if self.scaleObj then self.scaleObj.Scale = scale end
    self:ApplySize(false)
    self:ApplyLayoutMode()
    self:ClampPosition()
end

function UIKit:ClampPosition()
    local vx, vy = viewportSize()
    local s = self.uiScale or 1
    local w = (self.winW or STAGE_W) * s
    local h = (self.winH or STAGE_H) * s
    local pos = self.root.Position
    local halfW, halfH = w / 2, h / 2
    local maxX = math.max(0, vx / 2 - halfW - 16)
    local minY = 48 + halfH - vy / 2
    local maxY = (vy - 60 - halfH) - vy / 2
    if minY > maxY then minY, maxY = 0, 0 end
    local x = math.clamp(pos.X.Offset, -maxX, maxX)
    local y = math.clamp(pos.Y.Offset, minY, maxY)
    if x ~= pos.X.Offset or y ~= pos.Y.Offset then
        self.root.Position = UDim2.new(0.5, x, 0.5, y)
    end
end

-- 开 / 收转场 ---------------------------------------------------------------------------------
--  旧实现是 gui.Enabled 的零帧硬切：收起瞬间消失、点胶囊瞬间出现；后来用过一层全屏
--  黑场盖住切换瞬间，实机反馈是「收起时整屏一黑」，挡视野。现在改为不遮屏的交叉过渡：
--    收起  0.00s  版面上下向中线合拢 / 轻微缩退 / 压暗层同步撤掉 / 刊头细线收拢
--          0.00s  胶囊同步落下淡入（它自己的 0.42s 入场）
--          0.37s  版面只剩一条扫描线宽，此时禁用 gui，全程没有任何遮罩压黑画面
--    打开  0.00s  胶囊收小左滑并淡出（0.18s）/ 立刻启用 gui
--          0.00s  版面从一条线展开、由 96% 浮回 100% / 压暗层淡入 / 刊头细线重新画出
--          0.55s  动效结束；环境动效循环常驻，重开即恢复
--  合拢靠 root.Size 的高度 + ClipsDescendants 裁切实现，是纯几何退场：不需要全屏遮罩，
--  也不把版面渲染成纹理（CanvasGroup 在缩放时会让文字发糊，且对圆角/渐变有渲染歧义）。
local TRANS_SCALE = 0.96

function UIKit:_Entrance()
    if not self.root or not self.root.Parent then return end
    local s = self.uiScale or 1
    local baseX = self.root.Position.X.Offset
    local baseY = self.root.Position.Y.Offset
    local fullW = self.root.Size.X.Offset
    local fullH = self.root.Size.Y.Offset
    self.scrim.BackgroundTransparency = 1
    self.scaleObj.Scale = s * TRANS_SCALE
    self.root.Position = UDim2.new(0.5, baseX, 0.5, baseY + 18)
    self.root.Size = UDim2.new(0, fullW, 0, 0)
    tw(self.scrim, MOTION.slow, { BackgroundTransparency = 0.58 })
    tw(self.root, MOTION.slow, { Size = UDim2.new(0, fullW, 0, fullH) }, MOTION.expo)
    tw(self.scaleObj, MOTION.slow, { Scale = s }, MOTION.expo)
    tw(self.root, MOTION.slow, { Position = UDim2.new(0.5, baseX, 0.5, baseY) }, MOTION.expo)
    if self.mastRule then
        self.mastRule.Size = UDim2.new(0, 0, 0, 1)
        tw(self.mastRule, 0.75, { Size = UDim2.new(1, 0, 0, 1) }, MOTION.expo)
    end
end

function UIKit:_Exit()
    if not self.root or not self.root.Parent then return end
    local s = self.uiScale or 1
    local fullW = self.root.Size.X.Offset
    tw(self.root, MOTION.trans, { Size = UDim2.new(0, fullW, 0, 0) }, MOTION.ease)
    tw(self.scrim, MOTION.trans, { BackgroundTransparency = 1 }, MOTION.ease)
    tw(self.scaleObj, MOTION.trans, { Scale = s * 0.97 }, MOTION.ease)
    if self.mastRule then
        tw(self.mastRule, MOTION.trans, { Size = UDim2.new(0, 0, 0, 1) }, MOTION.ease)
    end
end

-- 胶囊退场：整体收小 + 左滑 + 逐个淡出，动画走完再销毁，而不是点一下就凭空消失
function UIKit:_DismissPill()
    local g, hit = self.exitPillGui, self.pillRef
    self.exitPillGui, self.pillRef = nil, nil
    if self.pillEndConn then
        pcall(function() self.pillEndConn:Disconnect() end)
        self.pillEndConn = nil
    end
    if not g then return end
    if hit and hit.Parent then
        local us = inst("UIScale", { Scale = 1 }, hit)
        tw(us, MOTION.pillOut, { Scale = 0.72 }, MOTION.ease)
        tw(hit, MOTION.pillOut, {
            Position = UDim2.new(0, -6, hit.Position.Y.Scale, hit.Position.Y.Offset),
        }, MOTION.ease)
        for _, f in ipairs(self.pillFadeFrames or {}) do
            if f and f.Parent then tw(f, MOTION.pillOut, { BackgroundTransparency = 1 }) end
        end
        for _, t in ipairs(self.pillFadeTexts or {}) do
            if t and t.Parent then tw(t, MOTION.pillOut, { TextTransparency = 1 }) end
        end
        for _, st in ipairs(self.pillFadeStrokes or {}) do
            if st and st.Parent then tw(st, MOTION.pillOut, { Transparency = 1 }) end
        end
    end
    self.pillFadeFrames, self.pillFadeTexts, self.pillFadeStrokes = nil, nil, nil
    task.delay(MOTION.pillOut + 0.05, function()
        if g and g.Parent then pcall(function() g:Destroy() end) end
    end)
end

function UIKit:SetOpen(open)
    open = open and true or false
    if self.open == open then
        -- 状态未变：只做几何校正，不重播动画（外部 API 可能被重复调用）
        if open and self.gui then self.gui.Enabled = true end
        self:ApplySize(false)
        self:ClampPosition()
        return
    end
    self._transToken = (self._transToken or 0) + 1
    local token = self._transToken
    self.open = open
    self:ApplySize(false)
    self:ClampPosition()
    if open then
        self:_DismissPill()
        if self.gui then self.gui.Enabled = true end
        self:_Entrance()
    else
        self:_Exit()
        task.delay(MOTION.trans + 0.03, function()
            if token ~= self._transToken then return end
            if self.gui then self.gui.Enabled = false end
        end)
    end
end

function UIKit:SetAccent(color)
    self.accent = color
    -- 主题色是全局令牌：模块层新创建的标签也会读到新值
    Palette.accent = color
    Palette.accentSoft = lighten(color, 0.55)
    Palette.accentInk = lighten(color, 0.45)
    Palette.accentGlow = mix(color, Color3.fromRGB(182, 232, 255), 0.6)
    Notify.accent = color
    if self.markGrad then
        self.markGrad.Color = ColorSequence.new(lighten(color, 0.18), darken(color, 0.22))
    end
    if self.bigSwitch then
        self.bigSwitch.render(self.current and self.current.on or false, color, false)
    end
    for _, s in ipairs(self.sections) do s:SetOn(s.on) end
    for owner, hook in pairs(self.accentHooks) do
        if owner.Parent then pcall(hook, color) end
    end
end

function UIKit:SetStats(on, total)
    total = total or #self.sections
    if self.bigNum then
        self.bigNum.Text = string.format("%02d", on)
        self.bigNum.TextColor3 = on > 0 and self.accent or Palette.text
    end
    if self.bigNumCap then
        self.bigNumCap.Text = "CHANNELS ACTIVE / " .. tostring(total)
    end
    if self.tapeCounter then
        self.tapeCounter.Text = string.format("%02d/%02d", on, total)
    end
    local ratio = (total > 0) and (on / total) or 0
    if self.vertFill then
        tw(self.vertFill, 0.35, { Size = UDim2.new(1, 0, ratio, 0) })
    end
    if self.tapeFill then
        tw(self.tapeFill, 0.35, { Size = UDim2.new(ratio, 0, 1, 0) })
    end
    if self.tapeDot then
        self.tapeDot.BackgroundColor3 = on > 0 and self.accent or Palette.text3
    end
    -- 信号矩阵：按 total 补齐格子，前 on 个点亮
    if self.signalMap then
        for i = 1, total do
            local cell = self.mapCells[i]
            if not cell then
                cell = inst("Frame", {
                    BackgroundColor3 = Palette.raised,
                    BackgroundTransparency = 0.4,
                    BorderSizePixel = 0,
                    LayoutOrder = i,
                }, self.signalMap)
                corner(cell, RADIUS.small)
                self.mapCells[i] = cell
            end
            local lit = (i <= on)
            tw(cell, 0.3, {
                BackgroundColor3 = lit and self.accent or Palette.raised,
                BackgroundTransparency = lit and 0 or 0.55,
            })
        end
        for i = total + 1, #self.mapCells do
            self.mapCells[i].Visible = false
        end
        for i = 1, total do
            self.mapCells[i].Visible = true
        end
    end
    if self.marquee then
        local names = {}
        for _, s in ipairs(self.sections) do
            if s.on then names[#names + 1] = string.upper(s.title) end
        end
        local line = (#names > 0) and table.concat(names, "   ·   ") or "ALL CHANNELS IDLE"
        self.marquee.Text = "ONYX / SIGNAL   ·   " .. line .. "   ·   " .. string.format("%02d/%02d ACTIVE", on, total) .. "   ·   "
    end
end

function UIKit:Status(str)
    if not self.tapeStatus then return end
    if self.tapeStatus.Text == str then return end
    self.tapeStatus.Text = str
    self.tapeStatus.TextColor3 = self.accent
    task.delay(0.45, function()
        if self.tapeStatus then tw(self.tapeStatus, 0.35, { TextColor3 = Palette.text2 }) end
    end)
end

-- 快捷命令：同时渲染到遥测列、左列（备用）和磁带（中/窄屏），保证任何断点都能点到
function UIKit:SetQuickActions(list)
    self.quickActions = list
    local function clear(container, keep)
        if not container then return end
        for _, child in ipairs(container:GetChildren()) do
            if child:IsA("GuiObject") and child ~= keep then child:Destroy() end
        end
    end
    clear(self.quickBar)
    clear(self.tapeQuick)

    local function build(container, i, item, style)
        if not container then return end
        local btn = inst("TextButton", {
            Size = (style == "tape") and UDim2.new(0, 76, 1, 0) or UDim2.new(1, 0, 0, 30),
            BackgroundColor3 = WHITE,
            BackgroundTransparency = style == "tape" and 0.96 or 1,
            Text = "",
            AutoButtonColor = false,
            BorderSizePixel = 0,
            LayoutOrder = i,
        }, container)
        corner(btn, RADIUS.control)
        local edge = stroke(btn, WHITE, 0.88)
        local lbl = text(btn, (style == "tape") and "micro" or "caption", item[1], Palette.text3)
        lbl.Position = UDim2.new(0, SPACE.sm, 0, 0)
        lbl.Size = UDim2.new(1, -SPACE.sm * 2, 1, 0)
        if style == "tape" then lbl.TextXAlignment = Enum.TextXAlignment.Center end
        hover(btn, "BackgroundTransparency", style == "tape" and 0.96 or 1, 0.93)
        hover(lbl, "TextColor3", Palette.text3, Palette.text)
        strokeHover(btn, edge, 0.88, 0.5)
        press(btn)
        btn.MouseButton1Click:Connect(function()
            ripple(btn, self.accent)
            local ok, err = pcall(item[2])
            if not ok then Log.error("快捷操作「" .. tostring(item[1]) .. "」失败: " .. tostring(err)) end
        end)
    end

    for i = 1, #list do
        build(self.quickBar, i, list[i], "rail")
        build(self.tapeQuick, i, list[i], "tape")
    end
    self:_layoutRailList()
end

function UIKit:_layoutRailList()
    -- 保留方法名以兼容原调用时序；本设计的列高在 ApplyLayoutMode 里统一计算
end

-- 7.3 导航与分区 -------------------------------------------------------------------------------
function UIKit:Group(title)
    local wrap = inst("Frame", {
        Size = UDim2.new(1, 0, 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y,
        BackgroundTransparency = 1,
        LayoutOrder = #self.groups + 1,
    }, self.railV)
    listLayout(wrap, 2, false)

    local head = inst("Frame", {
        Size = UDim2.new(1, 0, 0, 30),
        BackgroundTransparency = 1,
        LayoutOrder = 0,
    }, wrap)
    local idx = string.format("%02d", #self.groups + 1)
    local label = text(head, "navGroup", idx .. "  /  " .. title, Palette.text3)
    label.Position = UDim2.new(0, SPACE.lg, 0, 8)
    label.Size = UDim2.new(1, -SPACE.lg - SPACE.md, 0, 14)
    local rule = hairline(head, 0.94)
    rule.Position = UDim2.new(0, SPACE.lg, 1, -1)
    rule.Size = UDim2.new(1, -SPACE.lg - SPACE.md, 0, 1)

    local content = inst("Frame", {
        Size = UDim2.new(1, 0, 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y,
        BackgroundTransparency = 1,
        LayoutOrder = 1,
    }, wrap)
    listLayout(content, 2, false)

    local group = { frame = wrap, content = content, title = title, count = 0 }
    table.insert(self.groups, group)
    return group
end

-- 竖排通道行：幽灵编号 + 名字 + 状态点 + 计数；选中时左侧信号条画出
function UIKit:_railRow(section)
    local host = (section.group and section.group.content) or self.railV
    local row = inst("TextButton", {
        Size = UDim2.new(1, 0, 0, 44),
        BackgroundColor3 = WHITE,
        BackgroundTransparency = 1,
        Text = "",
        AutoButtonColor = false,
        BorderSizePixel = 0,
        LayoutOrder = nextOrder(host),
    }, host)
    corner(row, RADIUS.card)

    local bar = inst("Frame", {
        Size = UDim2.new(0, 3, 1, -8),
        Position = UDim2.new(0, 0, 0, 4),
        BackgroundColor3 = section.owner.accent,
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
    }, row)
    corner(bar, 2)

    local ghost = mono(row, "ghost", string.format("%02d", #section.owner.sections + 1), Palette.text3)
    ghost.Font = Enum.Font.GothamBlack
    ghost.Position = UDim2.new(0, SPACE.lg, 0, 0)
    ghost.Size = UDim2.new(0, 40, 1, 0)
    ghost.TextTransparency = 0.72

    local name = text(row, "nav", section.title, Palette.text2)
    name.Position = UDim2.new(0, SPACE.lg + 46, 0, 0)
    name.Size = UDim2.new(1, -SPACE.lg - 46 - 56, 1, 0)

    local count = mono(row, "micro", "", Palette.text3)
    count.Position = UDim2.new(1, -56, 0, 0)
    count.Size = UDim2.new(0, 28, 1, 0)
    count.TextXAlignment = Enum.TextXAlignment.Right

    local dot = inst("Frame", {
        Size = UDim2.new(0, 6, 0, 6),
        Position = UDim2.new(1, -20, 0.5, -3),
        BackgroundColor3 = Palette.text3,
        BackgroundTransparency = 0.45,
        BorderSizePixel = 0,
    }, row)
    corner(dot, 3)

    -- 状态点单独一个热区：点名字只切页面，点圆点才切开关
    local dotBtn = inst("TextButton", {
        Size = UDim2.new(0, 28, 1, 0),
        Position = UDim2.new(1, -34, 0, 0),
        BackgroundTransparency = 1,
        Text = "",
        AutoButtonColor = false,
        BorderSizePixel = 0,
        ZIndex = 5,
    }, row)
    dotBtn.MouseButton1Click:Connect(function()
        if section.__toggle then
            local ok, err = pcall(section.__toggle, not section.on)
            if not ok then Log.error("切换「" .. tostring(section.title) .. "」失败: " .. tostring(err)) end
        end
    end)

    hover(row, "BackgroundTransparency", 1, 0.965)
    if hoverEnabled() then
        row.MouseEnter:Connect(function()
            tw(name, MOTION.fast, { Position = UDim2.new(0, SPACE.lg + 52, 0, 0) })
            tw(ghost, MOTION.fast, { TextTransparency = 0.35 })
        end)
        row.MouseLeave:Connect(function()
            tw(name, MOTION.base, { Position = UDim2.new(0, SPACE.lg + 46, 0, 0) })
            tw(ghost, MOTION.base, {
                TextTransparency = (section.owner.current == section) and 0.18 or 0.72,
            })
        end)
    end
    row.MouseButton1Click:Connect(function() section.owner:Select(section) end)

    section.owner.accentHooks[bar] = function(color) bar.BackgroundColor3 = color end
    return { row = row, bar = bar, ghost = ghost, name = name, count = count, dot = dot, dotBtn = dotBtn }
end

-- 横向通道胶囊（COMPACT）
function UIKit:_chip(section)
    local chip = inst("TextButton", {
        Size = UDim2.new(0, 104, 0, 36),
        BackgroundColor3 = WHITE,
        BackgroundTransparency = 0.97,
        Text = "",
        AutoButtonColor = false,
        BorderSizePixel = 0,
        LayoutOrder = #section.owner.sections + 1,
    }, section.owner.railH)
    corner(chip, RADIUS.chip)
    local edge = stroke(chip, WHITE, 0.9)

    local num = mono(chip, "micro", string.format("%02d", #section.owner.sections + 1), Palette.text3)
    num.Position = UDim2.new(0, 8, 0, 0)
    num.Size = UDim2.new(0, 22, 1, 0)

    local name = text(chip, "nav", section.title, Palette.text2)
    name.Position = UDim2.new(0, 30, 0, 0)
    name.Size = UDim2.new(1, -38, 1, 0)
    name.TextSize = 12

    local dot = inst("Frame", {
        Size = UDim2.new(0, 4, 0, 4),
        Position = UDim2.new(1, -10, 0.5, -2),
        BackgroundColor3 = Palette.text3,
        BackgroundTransparency = 0.45,
        BorderSizePixel = 0,
    }, chip)
    corner(dot, 2)

    hover(chip, "BackgroundTransparency", 0.97, 0.92)
    chip.MouseButton1Click:Connect(function() section.owner:Select(section) end)
    return { chip = chip, name = name, dot = dot, edge = edge, num = num }
end

function UIKit:Section(group, title, subtitle, onToggle)
    local section = {
        frame = nil,
        body = nil,
        count = 0,
        title = title,
        desc = subtitle or "",
        group = group,
        on = false,
        expanded = false,
        owner = self,
        __toggle = onToggle,
        meta = 0,
    }

    section.rail = self:_railRow(section)
    section.frame = section.rail.row
    section.chip = self:_chip(section)

    local body = inst("ScrollingFrame", {
        Name = "Pane_" .. tostring(title),
        Size = UDim2.new(1, 0, 1, 0),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        Visible = false,
        ScrollBarThickness = 2,
        ScrollBarImageColor3 = Palette.accent,
        ScrollBarImageTransparency = 0.8,
        CanvasSize = UDim2.new(0, 0, 0, 0),
        AutomaticCanvasSize = Enum.AutomaticSize.Y,
        ScrollingDirection = Enum.ScrollingDirection.Y,
        ClipsDescendants = true,
    }, self.paneHost)
    inst("UIPadding", {
        PaddingLeft = UDim.new(0, SPACE.xl),
        PaddingRight = UDim.new(0, SPACE.xl),
        PaddingTop = UDim.new(0, SPACE.sm),
        PaddingBottom = UDim.new(0, SPACE.xxl),
    }, body)
    local layout = listLayout(body, 2, false)
    section.body = body
    self.accentHooks[body] = function(color) body.ScrollBarImageColor3 = color end

    function section:SetOn(on)
        local want = on and true or false
        self.on = want
        local c = want and self.owner.accent or Palette.text3
        tw(self.rail.dot, MOTION.base, { BackgroundColor3 = c, BackgroundTransparency = want and 0 or 0.45 })
        tw(self.chip.dot, MOTION.base, { BackgroundColor3 = c, BackgroundTransparency = want and 0 or 0.45 })
        tw(self.rail.bar, MOTION.base, {
            BackgroundTransparency = (self.owner.current == self and want) and 0 or 1,
        })
        tw(self.chip.edge, MOTION.base, {
            Color = want and self.owner.accent or WHITE,
            Transparency = want and 0.6 or 0.9,
        })
        if self.owner.current == self then self.owner:_syncHeader() end
    end

    function section:Activate()
        if not self.on and onToggle then pcall(onToggle, true) end
        self:SetOn(true)
        self.owner:Select(self)
    end

    function section:Expand(state)
        if state then
            self:SetOn(self.on)
            self.owner:Select(self)
        else
            self.expanded = false
            body.Visible = false
            if self.owner.current == self then
                self.owner.current = nil
                self.rail.bar.BackgroundTransparency = 1
                self.owner:_syncHeader()
            end
        end
    end

    function section:Fail(msg)
        local box = inst("Frame", {
            Size = UDim2.new(1, 0, 0, 58),
            BackgroundColor3 = Palette.danger,
            BackgroundTransparency = 0.86,
            BorderSizePixel = 0,
            LayoutOrder = nextOrder(body),
        }, body)
        corner(box, RADIUS.card)
        local t1 = text(box, "field", "此通道界面加载失败", Color3.fromRGB(255, 178, 178))
        t1.Position = UDim2.new(0, SPACE.md, 0, 8)
        t1.Size = UDim2.new(1, -SPACE.md * 2, 0, 18)
        local t2 = mono(box, "micro", tostring(msg or ""), Color3.fromRGB(230, 156, 156))
        t2.Position = UDim2.new(0, SPACE.md, 0, 30)
        t2.Size = UDim2.new(1, -SPACE.md * 2, 0, 18)
        t2.TextTruncate = Enum.TextTruncate.AtEnd
        self.owner:Select(self)
    end

    function section:SetMeta(count)
        self.meta = count
        self.rail.count.Text = (count and count > 0) and string.format("%02d", count) or ""
        if self.owner.current == self then self.owner:_syncHeader() end
    end

    table.insert(self.sections, section)
    if group then group.count = (group.count or 0) + 1 end

    -- 错峰入场：新通道行从左侧轻推入位
    local n = #self.sections
    if n <= 20 then
        section.rail.row.Position = UDim2.new(0, -14, 0, 0)
        task.delay(0.05 + n * 0.025, function()
            if section.rail.row and section.rail.row.Parent then
                tw(section.rail.row, 0.4, { Position = UDim2.new(0, 0, 0, 0) }, MOTION.expo)
            end
        end)
    end

    if #self.sections == 1 then self:Select(section) end
    return section
end

function UIKit:Select(section)
    if not section then return end
    local prev = self.current
    if prev == section and section.body.Visible then return end

    for _, s in ipairs(self.sections) do
        s.body.Visible = (s == section)
        s.expanded = (s == section)
        if s ~= section then
            s.rail.bar.BackgroundTransparency = 1
            s.rail.name.TextColor3 = Palette.text2
            s.rail.name.Font = Enum.Font.GothamMedium
            s.rail.row.BackgroundTransparency = 1
            s.rail.ghost.TextTransparency = 0.72
            s.chip.chip.BackgroundTransparency = 0.97
            s.chip.name.TextColor3 = Palette.text2
            s.chip.name.Font = Enum.Font.GothamMedium
        end
    end
    section.rail.row.BackgroundTransparency = 0.955
    section.rail.name.TextColor3 = Palette.text
    section.rail.name.Font = Enum.Font.GothamBold
    section.rail.ghost.TextTransparency = 0.18
    section.rail.bar.BackgroundTransparency = section.on and 0 or 1
    section.chip.chip.BackgroundTransparency = 0.9
    section.chip.name.TextColor3 = Palette.text
    section.chip.name.Font = Enum.Font.GothamBold

    self.current = section
    self:_syncHeader()

    -- 幕布转场：从左扫入再向右退出，切换发生在被遮住的那一瞬
    if prev ~= section and self.wipe then
        self._wipeToken = self._wipeToken + 1
        local token = self._wipeToken
        local wipe = self.wipe
        wipe.Position = UDim2.new(-1, 0, 0, 0)
        wipe.Visible = true
        tw(wipe, MOTION.wipe, { Position = UDim2.new(0, 0, 0, 0) }, MOTION.ease, Enum.EasingDirection.InOut)
        task.spawn(function()
            task.wait(MOTION.wipe + 0.01)
            if token ~= self._wipeToken then return end
            tw(wipe, 0.26, { Position = UDim2.new(1, 0, 0, 0) }, MOTION.ease, Enum.EasingDirection.InOut)
            task.wait(0.28)
            if token == self._wipeToken then wipe.Visible = false end
        end)
    end
end

function UIKit:_syncHeader()
    local sec = self.current
    if not sec then
        self.stageTitle.Text = "—"
        self.stageDesc.Text = ""
        self.stageChannel.Text = "CH -- / —"
        self.stateChip.Text = "IDLE"
        self.bigSwitch.render(false, self.accent, false)
        return
    end
    local index = 0
    for i, s in ipairs(self.sections) do
        if s == sec then index = i break end
    end
    local groupName = sec.group and sec.group.title or "UNASSIGNED"
    self.stageChannel.Text = string.format("CH %02d  /  %s", index, string.upper(groupName))
    self.stageTitle.Text = sec.title
    self.stageDesc.Text = (sec.desc ~= "" and sec.desc or "此通道没有额外说明")
    self.stageParams.Text = "PARAMETERS / " .. string.format("%02d", sec.meta or 0)
    self.stateChip.Text = sec.on and "ACTIVE" or "IDLE"
    self.stateChip.TextColor3 = sec.on and Palette.bg or Palette.text
    self.stateChipBg.BackgroundTransparency = sec.on and 0 or 0.86
    self.bigSwitch.render(sec.on, self.accent, true)
end

function UIKit:Filter(keyword)
    keyword = string.lower(tostring(keyword or ""))
    local visible, firstVisible = 0, nil
    for _, s in ipairs(self.sections) do
        local hay = string.lower(s.title .. " " .. s.desc)
        local hit = (keyword == "") or (string.find(hay, keyword, 1, true) ~= nil)
        s.frame.Visible = hit
        s.chip.chip.Visible = hit
        if hit then visible = visible + 1 firstVisible = firstVisible or s end
    end
    for _, g in ipairs(self.groups) do
        local any = false
        for _, s in ipairs(self.sections) do
            if s.group == g and s.frame.Visible then any = true break end
        end
        g.frame.Visible = any
    end
    if self.emptyState then
        self.emptyState.Visible = (visible == 0)
        if visible == 0 and keyword ~= "" and self.emptyText then
            self.emptyText.Text = "NO MATCH / " .. string.upper(tostring(keyword))
        end
    end
    if visible > 0 and self.current and not self.current.frame.Visible then
        self:Select(firstVisible)
    end
end

-- 7.4 控件：规格表式行 -------------------------------------------------------------------------
local rowHover = setmetatable({}, { __mode = "k" })

-- 一行 = 左侧序号槽 + 内容 + 底部 1px 细线
function UIKit:_specRow(parent, height)
    local host = resolveParent(parent)
    local row = inst("Frame", {
        Size = UDim2.new(1, 0, 0, height or 56),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        LayoutOrder = nextOrder(parent),
    }, host)
    if height == nil then
        row.Size = UDim2.new(1, 0, 0, 0)
        row.AutomaticSize = Enum.AutomaticSize.Y
    end

    local idx = mono(row, "micro", string.format("%02d", row.LayoutOrder), Palette.text3)
    idx.Position = UDim2.new(0, 0, 0, 6)
    idx.Size = UDim2.new(0, 30, 0, height or 40)
    idx.TextYAlignment = Enum.TextYAlignment.Top
    idx.TextTransparency = 0.25

    local rule = hairline(row, 0.94)
    rule.Position = UDim2.new(0, 0, 1, -1)
    rule.Active = false

    local glowLayer = overlay(row, 1, RADIUS.card)
    -- 自动高度的行不能用 scale=1 的子层，否则会形成尺寸回环
    if height == nil then
        glowLayer.Size = UDim2.new(1, 0, 0, 40)
    end
    rowHover[row] = glowLayer
    return row
end

local function rowHoverBind(row)
    local layer = rowHover[row]
    if not layer or not hoverEnabled() then return end
    row.MouseEnter:Connect(function() tw(layer, MOTION.fast, { BackgroundTransparency = 0.975 }) end)
    row.MouseLeave:Connect(function() tw(layer, MOTION.base, { BackgroundTransparency = 1 }) end)
end

function UIKit:Row(parent, height)
    local row = self:_specRow(parent, height)
    rowHoverBind(row)
    return row
end

function UIKit:Label(parent, str, height)
    local row = self:_specRow(parent, height)
    local lbl = text(row, "caption", str, Palette.text2)
    lbl.Position = UDim2.new(0, 38, 0, 0)
    lbl.Size = UDim2.new(1, -38, 0, 0)
    lbl.TextWrapped = true
    lbl.TextTruncate = Enum.TextTruncate.None
    lbl.TextColor3 = Palette.text3
    lbl.AutomaticSize = Enum.AutomaticSize.Y
    lbl.TextYAlignment = Enum.TextYAlignment.Top
    lbl.TextTransparency = 0.12
    return lbl
end

function UIKit:Stat(parent, caption, initial)
    local row = self:Row(parent, 78)
    local cap = text(row, "channel", caption, Palette.text3)
    cap.Position = UDim2.new(0, 38, 0, 8)
    cap.Size = UDim2.new(1, -38, 0, 14)
    local value = mono(row, "value", initial or "—", Palette.text)
    value.Font = Enum.Font.GothamBlack
    value.Position = UDim2.new(0, 38, 0, 28)
    value.Size = UDim2.new(1, -38, 0, 40)
    value.TextTruncate = Enum.TextTruncate.AtEnd
    return value
end

function UIKit:Input(parent, caption, placeholder, initial, onSubmit)
    local row = self:Row(parent, 66)
    local cap = text(row, "channel", caption, Palette.text3)
    cap.Position = UDim2.new(0, 38, 0, 6)
    cap.Size = UDim2.new(1, -38, 0, 14)

    local box = inst("TextBox", {
        Position = UDim2.new(0, 38, 0, 26),
        Size = UDim2.new(1, -38, 0, 30),
        BackgroundColor3 = Palette.sunken,
        BackgroundTransparency = 0.35,
        Font = Enum.Font.Gotham,
        TextSize = 13,
        TextColor3 = Palette.text,
        PlaceholderColor3 = Palette.text3,
        PlaceholderText = placeholder or "",
        Text = initial or "",
        ClearTextOnFocus = false,
        TextXAlignment = Enum.TextXAlignment.Left,
    }, row)
    corner(box, RADIUS.card)
    inst("UIPadding", { PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10) }, box)
    local edge = stroke(box, WHITE, 0.9)
    box.Focused:Connect(function()
        tw(edge, MOTION.fast, { Color = self.accent, Transparency = 0.35 })
    end)
    box.FocusLost:Connect(function()
        tw(edge, MOTION.base, { Color = WHITE, Transparency = 0.9 })
        local ok, err = pcall(onSubmit, box.Text)
        if not ok then Log.error("输入框「" .. tostring(caption) .. "」执行出错: " .. tostring(err)) end
    end)
    return box
end

function UIKit:Toggle(parent, label, value, callback)
    local row = self:Row(parent, 58)
    rowHoverBind(row)
    local name = text(row, "field", label, Palette.text)
    name.Position = UDim2.new(0, 38, 0, 0)
    name.Size = UDim2.new(1, -38 - 132, 1, 0)
    name.TextWrapped = true
    name.TextTruncate = Enum.TextTruncate.AtEnd

    local gate = makeSwitch(row, 96, 32)
    gate.holder.Position = UDim2.new(1, -104, 0.5, -20)

    local state = { on = value and true or false }
    local function render(animate) gate.render(state.on, self.accent, animate) end

    gate.button.MouseButton1Click:Connect(function()
        ripple(gate.button, self.accent)
        state.on = not state.on
        render(true)
        if state.on then
            local sec = sectionOf(parent)
            if sec then pcall(function() sec:Activate() end) end
        end
        local ok, err = pcall(callback, state.on)
        if not ok then Log.error("开关「" .. tostring(label) .. "」执行出错: " .. tostring(err)) end
    end)

    function state:Set(on)
        if self.on ~= (on and true or false) then
            self.on = on and true or false
            render(true)
            pcall(callback, self.on)
        end
    end

    self.accentHooks[gate.button] = function(color) gate.render(state.on, color, true) end
    state.__view = { button = gate.button, knob = gate.knob }
    render(false)
    return state
end

function UIKit:Slider(parent, label, min, max, step, value, callback)
    local row = self:Row(parent, 76)
    rowHoverBind(row)
    local name = text(row, "field", label, Palette.text)
    name.Position = UDim2.new(0, 38, 0, 8)
    name.Size = UDim2.new(1, -38 - 110, 0, 18)

    local valueLbl = mono(row, "value", Util.trimNumber(value), Palette.text)
    valueLbl.Font = Enum.Font.GothamBlack
    valueLbl.Position = UDim2.new(1, -100, 0, 4)
    valueLbl.Size = UDim2.new(0, 92, 0, 28)
    valueLbl.TextXAlignment = Enum.TextXAlignment.Right

    local track = inst("Frame", {
        Position = UDim2.new(0, 38, 0, 50),
        Size = UDim2.new(1, -38, 0, 3),
        BackgroundColor3 = WHITE,
        BackgroundTransparency = 0.88,
        BorderSizePixel = 0,
    }, row)
    corner(track, 2)

    -- 刻度：给细轨一点仪器感
    for i = 0, 10 do
        local tick = inst("Frame", {
            Size = UDim2.new(0, 1, 0, (i % 5 == 0) and 7 or 4),
            Position = UDim2.new(i / 10, 0, 0.5, (i % 5 == 0) and -3 or -1),
            BackgroundColor3 = WHITE,
            BackgroundTransparency = 0.9,
            BorderSizePixel = 0,
            Active = false,
        }, track)
        tick.Name = "Tick"
    end

    local fill = inst("Frame", {
        Size = UDim2.new((value - min) / math.max(max - min, 1e-6), 0, 1, 0),
        BackgroundColor3 = self.accent,
        BorderSizePixel = 0,
    }, track)
    corner(fill, 2)

    local knob = inst("Frame", {
        Size = UDim2.new(0, 12, 0, 12),
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.new((value - min) / math.max(max - min, 1e-6), 0, 0.5, 0),
        BackgroundColor3 = WHITE,
        BorderSizePixel = 0,
        ZIndex = 3,
        Active = false,
    }, track)
    corner(knob, 6)
    local knobScale = inst("UIScale", { Scale = 1 }, knob)

    local grab = inst("Frame", {
        Position = UDim2.new(0, 38, 0, 38),
        Size = UDim2.new(1, -38, 0, 28),
        BackgroundTransparency = 1,
        Active = true,
    }, row)

    local state = { value = value }
    local dragging = false
    local function paint(v)
        local ratio = math.clamp((v - min) / math.max(max - min, 1e-6), 0, 1)
        fill.Size = UDim2.new(ratio, 0, 1, 0)
        knob.Position = UDim2.new(ratio, 0, 0.5, 0)
        valueLbl.Text = Util.trimNumber(v)
    end
    local function apply(px)
        local abs, w = track.AbsolutePosition.X, track.AbsoluteSize.X
        if w <= 0 then return end
        local t = math.clamp((px - abs) / w, 0, 1)
        local stepped = math.clamp(Util.round(min + (max - min) * t, step), min, max)
        state.value = stepped
        paint(stepped)
        local ok, err = pcall(callback, stepped)
        if not ok then Log.error("滑块「" .. tostring(label) .. "」执行出错: " .. tostring(err)) end
    end
    local function beginDrag(inp)
        dragging = true
        tw(knobScale, MOTION.fast, { Scale = 1.35 })
        tw(valueLbl, MOTION.fast, { TextColor3 = self.accent })
        apply(inp.Position.X)
    end
    track.InputBegan:Connect(function(inp)
        if inp.UserInputType == Enum.UserInputType.MouseButton1
            or inp.UserInputType == Enum.UserInputType.Touch then beginDrag(inp) end
    end)
    grab.InputBegan:Connect(function(inp)
        if inp.UserInputType == Enum.UserInputType.MouseButton1
            or inp.UserInputType == Enum.UserInputType.Touch then beginDrag(inp) end
    end)
    on(UserInputService.InputChanged, function(inp)
        if dragging and (inp.UserInputType == Enum.UserInputType.MouseMovement
            or inp.UserInputType == Enum.UserInputType.Touch) then apply(inp.Position.X) end
    end)
    on(UserInputService.InputEnded, function(inp)
        if inp.UserInputType == Enum.UserInputType.MouseButton1
            or inp.UserInputType == Enum.UserInputType.Touch then
            if dragging then
                dragging = false
                tw(knobScale, MOTION.base, { Scale = 1 })
                tw(valueLbl, MOTION.base, { TextColor3 = Palette.text })
            end
        end
    end)

    function state:Set(v)
        v = math.clamp(Util.round(v, step), min, max)
        self.value = v
        paint(v)
        pcall(callback, v)
    end

    self.accentHooks[fill] = function(color) fill.BackgroundColor3 = color end
    state.__view = { track = track, fill = fill, knob = knob, label = valueLbl }
    paint(value)
    return state
end

function UIKit:Button(parent, labelText, callback)
    local row = self:_specRow(parent, 50)
    local btn = inst("TextButton", {
        Size = UDim2.new(1, -30, 1, -1),
        Position = UDim2.new(0, 30, 0, 0),
        BackgroundColor3 = WHITE,
        BackgroundTransparency = 1,
        Text = "",
        AutoButtonColor = false,
        BorderSizePixel = 0,
    }, row)
    corner(btn, RADIUS.control)
    local label = text(btn, "field", labelText, Palette.text2)
    label.Position = UDim2.new(0, SPACE.sm, 0, 0)
    label.Size = UDim2.new(1, -SPACE.sm - 30, 1, 0)
    label.TextTruncate = Enum.TextTruncate.AtEnd
    local arrow = makeChevron(btn, 14, Palette.text3)
    arrow.holder.Position = UDim2.new(1, -22, 0.5, -7)

    hover(btn, "BackgroundTransparency", 1, 0.965)
    hover(label, "TextColor3", Palette.text2, Palette.text)
    if hoverEnabled() then
        btn.MouseEnter:Connect(function()
            tw(arrow.holder, MOTION.fast, { Position = UDim2.new(1, -16, 0.5, -7) })
            tw(arrow.line, MOTION.fast, { BackgroundColor3 = self.accent })
            tw(arrow.up, MOTION.fast, { BackgroundColor3 = self.accent })
            tw(arrow.down, MOTION.fast, { BackgroundColor3 = self.accent })
            tw(label, MOTION.fast, { Position = UDim2.new(0, SPACE.sm + 5, 0, 0) })
        end)
        btn.MouseLeave:Connect(function()
            tw(arrow.holder, MOTION.base, { Position = UDim2.new(1, -22, 0.5, -7) })
            tw(arrow.line, MOTION.base, { BackgroundColor3 = Palette.text3 })
            tw(arrow.up, MOTION.base, { BackgroundColor3 = Palette.text3 })
            tw(arrow.down, MOTION.base, { BackgroundColor3 = Palette.text3 })
            tw(label, MOTION.base, { Position = UDim2.new(0, SPACE.sm, 0, 0) })
        end)
    end
    press(btn)
    btn.MouseButton1Click:Connect(function()
        ripple(btn, self.accent)
        local sec = sectionOf(parent)
        if sec then pcall(function() sec:Activate() end) end
        local ok, err = pcall(callback)
        if not ok then Log.error("按钮「" .. tostring(labelText) .. "」执行出错: " .. tostring(err)) end
    end)
    return btn
end

function UIKit:List(parent, height)
    local frame = self:_specRow(parent, height or 120)
    local scroll = inst("ScrollingFrame", {
        Position = UDim2.new(0, 38, 0, 4),
        Size = UDim2.new(1, -38, 1, -10),
        BackgroundColor3 = Palette.sunken,
        BackgroundTransparency = 0.35,
        BorderSizePixel = 0,
        ClipsDescendants = true,
        ScrollBarThickness = 2,
        ScrollBarImageColor3 = Palette.accent,
        ScrollBarImageTransparency = 0.8,
        CanvasSize = UDim2.new(0, 0, 0, 0),
        AutomaticCanvasSize = Enum.AutomaticSize.Y,
        ScrollingDirection = Enum.ScrollingDirection.Y,
    }, frame)
    corner(scroll, RADIUS.card)
    stroke(scroll, WHITE, 0.92)
    inst("UIPadding", {
        PaddingLeft = UDim.new(0, 6),
        PaddingRight = UDim.new(0, 6),
        PaddingTop = UDim.new(0, 6),
        PaddingBottom = UDim.new(0, 6),
    }, scroll)
    listLayout(scroll, 2, false)
    self.accentHooks[scroll] = function(color) scroll.ScrollBarImageColor3 = color end
    return scroll
end

function UIKit:ClearList(list)
    if not list then return end
    for _, child in ipairs(list:GetChildren()) do
        if child:IsA("GuiObject") then child:Destroy() end
    end
end

function UIKit:ListButton(list, labelText, callback, order)
    local btn = inst("TextButton", {
        Size = UDim2.new(1, 0, 0, 30),
        BackgroundColor3 = WHITE,
        BackgroundTransparency = 1,
        Text = "  " .. tostring(labelText),
        Font = Enum.Font.Gotham,
        TextSize = 12,
        TextColor3 = Palette.text2,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd,
        AutoButtonColor = false,
        BorderSizePixel = 0,
        LayoutOrder = order or 0,
    }, list)
    corner(btn, RADIUS.control)
    hover(btn, "BackgroundTransparency", 1, 0.955)
    hover(btn, "TextColor3", Palette.text2, Palette.text)
    btn.MouseButton1Click:Connect(function()
        local ok, err = pcall(callback)
        if not ok then Log.error("列表按钮执行出错: " .. tostring(err)) end
    end)
    return btn
end

function UIKit:LoadingRow(list, labelText)
    local btn = self:ListButton(list, labelText, function() end, 0)
    btn.Text = "     " .. tostring(labelText)
    btn.TextColor3 = Palette.text3
    btn.Active = false
    local ring = inst("Frame", {
        Size = UDim2.new(0, 10, 0, 10),
        Position = UDim2.new(0, 12, 0.5, -5),
        BackgroundTransparency = 1,
        Active = false,
    }, btn)
    corner(ring, 5)
    local s = stroke(ring, Palette.accent, 0.2, 2)
    task.spawn(function()
        local angle = 0
        while btn.Parent and isAlive() do
            angle = (angle + 180) % 360
            tw(ring, 0.9, { Rotation = angle }, MOTION.sine)
            task.wait(0.95)
        end
    end)
    return btn
end

function UIKit:EmptyHint(list, title, hint)
    local box = inst("Frame", {
        Size = UDim2.new(1, 0, 0, 72),
        BackgroundTransparency = 1,
        LayoutOrder = 0,
    }, list)
    local t1 = text(box, "field", title, Palette.text2)
    t1.Position = UDim2.new(0, 0, 0, 14)
    t1.Size = UDim2.new(1, 0, 0, 20)
    t1.TextXAlignment = Enum.TextXAlignment.Center
    local t2 = text(box, "caption", hint or "", Palette.text3)
    t2.Position = UDim2.new(0, 0, 0, 38)
    t2.Size = UDim2.new(1, 0, 0, 18)
    t2.TextXAlignment = Enum.TextXAlignment.Center
    t2.TextTruncate = Enum.TextTruncate.AtEnd
    return box
end

function UIKit:Destroy()
    if self.pillEndConn then
        pcall(function() self.pillEndConn:Disconnect() end)
        self.pillEndConn = nil
    end
    if self.gui and self.gui.Parent then pcall(function() self.gui:Destroy() end) end
    if self.exitPillGui and self.exitPillGui.Parent then pcall(function() self.exitPillGui:Destroy() end) end
end

--===============================================================================================
-- 8. 模块注册表
--===============================================================================================
local Registry = { modules = {}, order = {}, byAlias = {} }

function Registry.register(mod)
    assert(type(mod) == "table" and type(mod.id) == "string", "模块必须提供 id")
    if Registry.modules[mod.id] then
        Log.warn("模块重复注册: " .. mod.id)
        return
    end
    mod.state = mod.state or {}
    mod.enabled = false
    Registry.modules[mod.id] = mod
    if type(mod.alias) == "string" and mod.alias ~= "" then
        Registry.byAlias[mod.alias] = mod
    end
    table.insert(Registry.order, mod)
end

-- 同时接受英文 id 与中文别名，例如 get("movement") 与 get("移动") 等价
function Registry.resolve(id)
    if type(id) ~= "string" then
        return nil
    end
    return Registry.modules[id] or Registry.byAlias[id]
end

function Registry.get(id)
    return Registry.resolve(id)
end

-- 统一上下文：模块唯一可用的外部能力入口
local ctx = {
    bus      = Bus,
    store    = Store,
    notify   = function(text, kind) Bus.notify:Fire(text, kind) end,
    keys     = Keys,
    log      = Log,
    util     = Util,
    signal   = newSignal,
    player   = LocalPlayer,
}

function Registry.setEnabled(id, want)
    local mod = Registry.resolve(id)
    if not mod then
        Notify.push("找不到模块：" .. tostring(id), "error")
        return false
    end
    want = want and true or false
    if mod.enabled == want then
        return true
    end

    if want then
        local ok, err = pcall(function()
            if not mod.__initialized then
                if mod.init then
                    mod.init(ctx, mod)
                end
                mod.__initialized = true
            end
            if mod.enable then
                mod.enable(ctx, mod)
            end
        end)
        if not ok then
            Log.error("启用「" .. mod.name .. "」失败: " .. tostring(err))
            Notify.push("「" .. mod.name .. "」启动失败", "error")
            return false
        end
        mod.enabled = true
        Bus.moduleEnabled:Fire(mod.id)
    else
        local ok, err = pcall(function()
            if mod.disable then
                mod.disable(ctx, mod)
            end
        end)
        if not ok then
            Log.error("停用「" .. mod.name .. "」失败: " .. tostring(err))
        end
        mod.enabled = false
        Bus.moduleDisabled:Fire(mod.id)
    end

    -- 卸载过程中不写盘：否则会把"全部已关闭"持久化，重载后模块全丢
    if Life.alive then
        Store:set("enabled." .. mod.id, mod.enabled)
    end
    return true
end

function Registry.call(id, method, ...)
    local mod = Registry.resolve(id)
    if not mod then
        return nil, "找不到模块：" .. tostring(id)
    end
    local fn = mod.api and mod.api[method] or mod[method]
    if type(fn) ~= "function" then
        return nil, "「" .. mod.name .. "」没有方法 " .. tostring(method)
    end
    local packed = { pcall(fn, ...) }
    if not packed[1] then
        Log.error(mod.name .. "." .. tostring(method) .. " 执行出错: " .. tostring(packed[2]))
        return nil, packed[2]
    end
    return packed[2], packed[3]
end

--===============================================================================================
-- 9. 模块：Movement（原 UtilityWidget-client-settings）
--===============================================================================================
Registry.register({
    id = "movement",
    alias = "移动",
    name = "移动",
    desc = "速度、跳跃、飞行、穿墙、无限跳、视野",

    state = {
        speed = 16,
        jump = 50,
        fov = 70,
        flySpeed = 50,   -- 原脚本常量：飞行速度固定 50，E/Q 上下各乘 2
        fly = false,
        noclip = false,
        infJump = false,
    },

    init = function(c, mod)
        local st = mod.state
        local flyBV, flyGyro = nil, nil

        local function applyStats()
            local hum = Util.getHum()
            if not hum then
                return
            end
            hum.WalkSpeed = st.speed
            hum.UseJumpPower = true
            hum.JumpPower = st.jump
        end
        mod.__applyStats = applyStats

        local function stopFly()
            if flyBV then
                flyBV:Destroy()
                flyBV = nil
            end
            if flyGyro then
                flyGyro:Destroy()
                flyGyro = nil
            end
            local hum = Util.getHum()
            if hum then
                hum.PlatformStand = false
            end
            pcall(function()
                workspace.CurrentCamera.CameraType = Enum.CameraType.Custom
            end)
        end

        local function startFly()
            local hrp = Util.getHRP()
            if not hrp then
                return
            end
            stopFly()
            flyGyro = inst("BodyGyro", {
                Name = "OnyxFlyGyro",
                P = 90000,
                MaxTorque = Vector3.new(9e9, 9e9, 9e9),
                CFrame = hrp.CFrame,
            }, hrp)
            flyBV = inst("BodyVelocity", {
                Name = "OnyxFly",
                MaxForce = Vector3.new(9e9, 9e9, 9e9),
                Velocity = Vector3.new(0, 0, 0),
            }, hrp)
            local hum = Util.getHum()
            if hum then
                hum.PlatformStand = true
            end
        end

        mod.__startFly = startFly
        mod.__stopFly = stopFly

        -- 速度/跳跃/视野的强制写回：10Hz 足够，没必要每帧写。
        -- 每帧写 Humanoid 属性会持续触发复制与物理刷新，是 movement 单项峰值 38ms 的主要来源。
        local enforceAcc = 0
        on(RunService.Heartbeat, function(dt)
            if mod.enabled then
                enforceAcc = enforceAcc + (tonumber(dt) or 0)
                if enforceAcc >= 0.1 then
                    enforceAcc = 0
                    local hum = Util.getHum()
                    if hum then
                        if hum.WalkSpeed ~= st.speed then
                            hum.WalkSpeed = st.speed
                        end
                        if hum.JumpPower ~= st.jump then
                            hum.UseJumpPower = true
                            hum.JumpPower = st.jump
                        end
                    end
                    local cam = workspace.CurrentCamera
                    if cam and cam.FieldOfView ~= st.fov then
                        cam.FieldOfView = st.fov
                    end
                end
            end

            -- 飞行：照原脚本的按键权重与朝向公式
            -- W/S/A/D 各 1 份，E/Q 上下各 2 份；方向跟随相机，速度固定 flySpeed
            if st.fly and mod.enabled and flyBV and flyBV.Parent then
                local cam = workspace.CurrentCamera
                if cam then
                    local a, q, v = 0, 0, 0
                    if UserInputService:IsKeyDown(Enum.KeyCode.A) then a = a - 1 end
                    if UserInputService:IsKeyDown(Enum.KeyCode.D) then a = a + 1 end
                    if UserInputService:IsKeyDown(Enum.KeyCode.W) then q = q + 1 end
                    if UserInputService:IsKeyDown(Enum.KeyCode.S) then q = q - 1 end
                    if UserInputService:IsKeyDown(Enum.KeyCode.E) then v = v + 2 end
                    if UserInputService:IsKeyDown(Enum.KeyCode.Q) then v = v - 2 end

                    local moving = (a ~= 0 or q ~= 0 or v ~= 0)
                    local speed = moving and (tonumber(st.flySpeed) or 50) or 0
                    pcall(function()
                        local offset = (cam.CFrame * CFrame.new(a, (q + v) * 0.2, 0).Position)
                            - cam.CFrame.Position
                        flyBV.Velocity = (cam.CFrame.LookVector * q + offset) * speed
                    end)
                    if flyGyro and flyGyro.Parent then
                        pcall(function()
                            flyGyro.CFrame = cam.CFrame
                        end)
                    end
                end
            end

        end)

        -- 穿墙：原脚本挂在 Stepped，每帧把仍有碰撞的零件关掉。
        -- 20Hz 足够（方块碰撞不需要逐帧），避免每帧 GetDescendants 一次角色。
        local nocAcc = 0
        on(RunService.Stepped, function(_, dt)
            if not st.noclip or not mod.enabled then
                nocAcc = 0
                return
            end
            nocAcc = nocAcc + (tonumber(dt) or 0)
            if nocAcc < 0.05 then
                return
            end
            nocAcc = 0
            local char = Util.getChar()
            if not char then
                return
            end
            for _, d in ipairs(char:GetDescendants()) do
                if d:IsA("BasePart") and d.CanCollide then
                    d.CanCollide = false
                end
            end
        end)

        on(UserInputService.JumpRequest, function()
            if not mod.enabled or not st.infJump then
                return
            end
            local hum = Util.getHum()
            if hum then
                hum:ChangeState(Enum.HumanoidStateType.Jumping)
            end
        end)

        local function restoreCollide(char)
            safe(function()
                for _, d in ipairs(char:GetDescendants()) do
                    if d:IsA("BasePart") then
                        d.CanCollide = true
                    end
                end
            end)
        end
        mod.__restoreCollide = restoreCollide

        on(LocalPlayer.CharacterAdded, function(char)
            task.wait(0.4)
            safe(applyStats)
            if st.fly and mod.enabled then
                safe(startFly)
            end
            Bus.characterAdded:Fire(char)
        end)

        task.delay(0.5, function()
            safe(applyStats)
        end)

        -- 对外接口：脚本里可直接调，不必点面板
        mod.api = {
            apply = function()
                applyStats()
            end,
            -- 恢复默认：与面板上的「恢复默认」按钮等价
            reset = function()
                st.speed = 16
                st.jump = 50
                st.fov = 70
                Store:set("movement.speed", 16)
                Store:set("movement.jump", 50)
                Store:set("movement.fov", 70)
                applyStats()
            end,
            fly = function(on)
                if on then
                    startFly()
                else
                    stopFly()
                end
            end,
            restoreCollide = function()
                local ch = LocalPlayer.Character
                if ch then
                    restoreCollide(ch)
                end
            end,
        }
    end,

    enable = function(c, mod)
        mod.state.fly = mod.state.fly or false
        if mod.state.fly then
            mod.__startFly()
        end
        if mod.__applyStats then
            mod.__applyStats()
        end
    end,

    disable = function(c, mod)
        if mod.__stopFly then
            mod.__stopFly()
        end
        local hum = Util.getHum()
        if hum then
            hum.WalkSpeed = 16
            hum.JumpPower = 50
        end
        local cam = workspace.CurrentCamera
        if cam then
            cam.FieldOfView = 70
        end
        local char = Util.getChar()
        if char then
            for _, d in ipairs(char:GetDescendants()) do
                if d:IsA("BasePart") then
                    d.CanCollide = true
                end
            end
        end
    end,

    build = function(section, ui, mod)
        local st = mod.state
        ui:Label(section, "角色属性会持续保持，重生后自动恢复。飞行时按 E 上升、Q 下降，方向跟随视角。")

        ui:Slider(section, "移动速度", 16, 250, 1, st.speed, function(v)
            st.speed = v
            Store:set("movement.speed", v)
            if mod.__applyStats then
                mod.__applyStats()
            end
        end)

        ui:Slider(section, "跳跃力", 20, 350, 1, st.jump, function(v)
            st.jump = v
            Store:set("movement.jump", v)
            if mod.__applyStats then
                mod.__applyStats()
            end
        end)

        ui:Slider(section, "视野范围", 40, 120, 1, st.fov, function(v)
            st.fov = v
            Store:set("movement.fov", v)
        end)

        ui:Toggle(section, "飞行（WASD 移动，E 上升，Q 下降）", st.fly, function(on)
            st.fly = on
            Store:set("movement.fly", on)
            if not mod.enabled then
                return
            end
            if on then
                mod.__startFly()
            else
                mod.__stopFly()
            end
        end)

        ui:Slider(section, "飞行速度", 10, 200, 1, st.flySpeed, function(v)
            st.flySpeed = v
            Store:set("movement.flySpeed", v)
        end)

        ui:Toggle(section, "穿墙（可穿过墙壁）", st.noclip, function(on)
            st.noclip = on
            Store:set("movement.noclip", on)
        end)

        ui:Toggle(section, "无限跳跃", st.infJump, function(on)
            st.infJump = on
            Store:set("movement.infJump", on)
        end)

        ui:Button(section, "恢复默认（速度 / 跳跃 / 视野）", function()
            st.speed, st.jump, st.fov = 16, 50, 70
            if mod.__applyStats then
                mod.__applyStats()
            end
            Notify.push("已恢复默认移动参数", "info")
        end)
    end,
})

--===============================================================================================
-- 10. 模块：Anti-AFK（原 OnyxAntiAfk）
-- 原脚本（ReSwift.clean.lua 53089-53104，开关 54732）：
--   LocalPlayer.Idled:Connect(function()
--     VirtualUser:CaptureController()
--     VirtualUser:ClickButton2(Vector2.new())
--   end)
-- 原脚本没有断开、没有状态、也不处理失败。这里保持同样的触发方式，补齐：
--   ① 失败要说出来（执行器禁用 VirtualUser 时原版是彻底静默的）
--   ② 可选定时保活（应对游戏自己的挂机判定，而不只是 Roblox 的 15 分钟空闲）
--   ③ 计数与上次触发时间，方便确认它到底有没有工作
--===============================================================================================
Registry.register({
    id = "antiafk",
    alias = "防挂机",
    name = "防挂机",
    desc = "阻止 Roblox 因长时间无操作而把人踢下线",

    state = {
        on = false,
        count = 0,
        last = 0,
        lastWhy = "",
        interval = 0,     -- 秒；0 = 只在系统判定挂机时触发
        reconnect = false, -- 18 分钟自动重连（输入注入全部失效时的兜底）
        since = 0,
    },

    init = function(c, mod)
        local st = mod.state
        local refs = {}
        mod.__refs = refs

        local conn
        local beatToken = 0

        local function now()
            local ok, t = pcall(os.time)
            return (ok and t) or 0
        end

        local function stamp(t)
            if not t or t <= 0 then
                return "—"
            end
            local ok, s = pcall(function()
                return os.date("%H:%M:%S", t)
            end)
            return (ok and s) or "—"
        end

        local function refresh()
            if refs.count then
                refs.count.Text = tostring(st.count or 0)
            end
            if refs.state then
                if (st.count or 0) == 0 then
                    refs.state.Text = "尚未触发（系统约 15 分钟无操作才发一次挂机事件）"
                else
                    refs.state.Text = string.format("已保活 %d 次 · 上次 %s（%s）",
                        st.count, stamp(st.last), tostring(st.lastWhy or "—"))
                end
            end
            if refs.beat then
                local gap = tonumber(st.interval) or 0
                refs.beat.Text = gap > 0
                    and string.format("定时保活：每 %d 秒一次", gap)
                    or "定时保活：关闭（改为 10 分钟兜底一次）"
            end
        end
        mod.__refresh = refresh

        -- 一次保活。
        -- 实测：VirtualUser 的虚拟点击、VirtualInputManager 的键鼠事件都只是"引擎内部模拟"，
        -- 在部分客户端不会重置闲置计时，照样 20 分钟被踢（278）。
        -- 所以顺序改成：执行器级系统输入优先（真正走 Windows 输入队列），引擎模拟垫后。
        local function pulse(why)
            local used = {}

            local function attempt(fn, label)
                local ok = pcall(fn)
                if ok then
                    used[#used + 1] = label
                end
                return ok
            end

            -- ① 执行器提供的系统级注入：只有这类能确保重置闲置计时
            local rel = rawget(_G, "mousemoverel")
            if type(rel) == "function" then
                attempt(function()
                    rel(1, 0)
                    rel(-1, 0)
                end, "系统鼠标")
            end

            local kp = rawget(_G, "keypress") or rawget(_G, "keyrelease")
            if type(kp) == "function" then
                local kr = rawget(_G, "keyrelease")
                local okPress = attempt(function()
                    kp(0x11)   -- VK_CONTROL
                end, "系统按键")
                if okPress and type(kr) == "function" then
                    task.wait(0.05)
                    pcall(kr, 0x11)
                end
            end

            -- ② 引擎内模拟（不一定有效，但成本低，一起发）
            local vim
            pcall(function()
                vim = game:GetService("VirtualInputManager")
            end)
            if vim then
                attempt(function()
                    vim:SendMouseMove(1, 1)
                end, "鼠标")
                attempt(function()
                    vim:SendMouseMove(2, 2)
                end, "鼠标2")

                local okKey = attempt(function()
                    vim:SendKeyEvent(true, Enum.KeyCode.RightControl, false, game)
                end, "按键")
                if okKey then
                    task.wait(0.03)
                    pcall(function()
                        vim:SendKeyEvent(false, Enum.KeyCode.RightControl, false, game)
                    end)
                end
            end

            -- ③ 最老的方案，保底
            local vu
            pcall(function()
                vu = game:GetService("VirtualUser")
            end)
            if vu then
                local okCap = pcall(function()
                    vu:CaptureController()
                end)
                local okClick = pcall(function()
                    vu:ClickButton2(Vector2.new(0, 0))
                end)
                if okCap or okClick then
                    used[#used + 1] = "虚拟点击"
                end
            end

            if #used == 0 then
                return false, "所有输入通道都不可用（执行器禁用了 VirtualInputManager 与 VirtualUser）"
            end

            st.count = (st.count or 0) + 1
            st.last = now()
            st.lastWhy = (why or "") .. "｜" .. table.concat(used, "+")
            refresh()
            return true
        end

        -- 距上次保活多久就强制兜底一次。系统闲置踢人是 20 分钟，10 分钟足够安全。
        local WATCHDOG = 600
        -- 输入注入全部无效时的兜底：18 分钟主动重连，抢在 20 分钟被踢之前
        local RECONNECT_AT = 1080

        local function tryReconnect()
            local jobId = game.JobId
            if not jobId or jobId == "" then
                return false
            end
            local ok = pcall(function()
                game:GetService("TeleportService"):TeleportToPlaceInstance(game.PlaceId, jobId, LocalPlayer)
            end)
            if ok then
                c.notify("防挂机：已主动重连同一服务器（会中断当前对局）", "warning")
            end
            return ok
        end

        -- 注意：不能用 st.on 当"已启动"标志。st.on 会随状态持久化，
        -- 脚本重载后恢复成 true，start() 就会直接 return，Idled 连接永远建不起来。
        local running = false

        local function start()
            if running then
                return true
            end
            running = true
            st.on = true
            if not st.last or st.last == 0 then
                st.last = now()   -- 别让兜底计时从"从没保活过"开始立刻触发
            end
            st.since = now()

            conn = LocalPlayer.Idled:Connect(function()
                if not st.on then
                    return
                end
                local ok, err = pulse("系统判定挂机")
                if ok then
                    Log.info("防挂机已触发")
                else
                    Log.error("防挂机失败：" .. tostring(err))
                    c.notify("防挂机没生效：" .. tostring(err) .. "，执行器可能禁用了 VirtualUser", "error")
                end
            end)

            beatToken = beatToken + 1
            local my = beatToken
            task.spawn(function()
                while st.on and beatToken == my do
                    -- 兜底重连：不管 interval 设多少都检查
                    if st.reconnect and (now() - (tonumber(st.since) or 0)) >= RECONNECT_AT then
                        tryReconnect()
                        return
                    end
                    local gap = tonumber(st.interval) or 0
                    if gap > 0 then
                        task.wait(gap)
                        if st.on and beatToken == my then
                            pulse("定时保活")
                        end
                    else
                        -- 间隔 0 = 只靠 Idled。但 Idled 在部分执行器/版本里根本不发，
                        -- 结果就是静默挂满 20 分钟被踢（错误 278）。这里补一个 10 分钟兜底。
                        task.wait(60)
                        if st.on and beatToken == my then
                            local last = tonumber(st.last) or 0
                            if last == 0 or (now() - last) >= WATCHDOG then
                                pulse("兜底保活（Idled 未触发）")
                            end
                        end
                    end
                end
            end)

            refresh()
            return true
        end

        local function stop()
            running = false
            st.on = false
            beatToken = beatToken + 1
            if conn then
                pcall(function()
                    conn:Disconnect()
                end)
                conn = nil
            end
            refresh()
        end

        mod.api = {
            start = start,
            stop = stop,
            pulse = pulse,
            isOn = function()
                return st.on
            end,
            stats = function()
                return st.count or 0, st.last, st.lastWhy
            end,
        }
    end,

    enable = function(c, mod)
        mod.api.start()
    end,

    disable = function(c, mod)
        mod.api.stop()
    end,

    build = function(section, ui, mod)
        local st = mod.state
        local refs = mod.__refs or {}
        mod.__refs = refs
        local refresh = mod.__refresh

        refs.count = ui:Stat(section, "已保活（次）", "0")
        refs.state = ui:Label(section, "尚未触发")
        refs.beat = ui:Label(section, "定时保活：关闭（改为 10 分钟兜底一次）")
        if refresh then
            refresh()
        end

        ui:Toggle(section, "开启防挂机", st.on, function(on)
            if not mod.api then
                return
            end
            if on then
                mod.api.start()
                Notify.push("已开启防挂机", "success")
            else
                mod.api.stop()
                Notify.push("已关闭防挂机", "info")
            end
        end)

        ui:Slider(section, "定时保活间隔（秒，0=关）", 0, 300, 30, tonumber(st.interval) or 0, function(v)
            st.interval = v
            Store:set("antiafk.interval", v)
            -- 间隔变了要重起心跳，否则旧循环还按老节奏跑
            if mod.api and st.on then
                mod.api.stop()
                mod.api.start()
            elseif refresh then
                refresh()
            end
        end)

        ui:Toggle(section, "临期自动重连（18 分钟，会中断对局）", st.reconnect, function(on)
            st.reconnect = on
            st.since = os.time()   -- 从开启这一刻重新计时，避免立刻触发
            if on then
                Notify.push("已开启：每 18 分钟主动重连同一服务器，抢在 20 分钟被踢之前。代价是当前对局中断。", "warning")
            else
                Notify.push("已关闭自动重连", "info")
            end
        end)

        ui:Button(section, "立即保活一次（测试）", function()
            if not mod.api then
                return
            end
            local ok, err = mod.api.pulse("手动测试")
            if ok then
                Notify.push("保活成功：已模拟一次点击", "success")
            else
                Notify.push("保活失败：" .. tostring(err), "error")
            end
        end)

        ui:Label(section, "保活会同时注入三种输入：鼠标移动、按键（右 Ctrl）、虚拟点击。只发虚拟点击在部分客户端不算用户输入，会照样被 278 踢。")
        ui:Label(section, "系统只在大约 15 分钟无操作后才发一次挂机事件，所以刚开启时“已保活”是 0，属正常。")
        ui:Label(section, "间隔设为 60 秒可以应付游戏自己的挂机判定；设为 0 时仍会在 10 分钟没有任何保活时兜底发一次。")
        ui:Label(section, "如果括号里始终没有「系统鼠标」，说明你的执行器没有提供系统级输入注入——这种引擎内模拟有些客户端不认。此时把「临期自动重连」打开，用重连换取不掉线。")
    end,
})

--===============================================================================================
-- 10.5 模块：金币农场（逐关传送领取 + 自杀重生循环）
-- 严格照搬原脚本 AutofarmWindowController 执行端（Onyx.clean.lua 63950–64700）：
--   ① 坐标：第 1 关 (160.161, 29.596, 973.814)；其余 (-51, 65, 984 + (n-1)*770)
--            静默模式改用 (70.024, 138.903, 1371.634 + (n-2)*770)
--   ② 脚块：Part "OnyxFeet"，Size (5,1,5)，透明、锚定、可碰撞，贴在 HRP 下方 2 格
--   ③ 节奏：第 1 关固定等 1.5 秒；其余等待 OtherData["Stage"..(n-1)] 的值字符数 > 2，最多 10 秒
--   ④ 领取：workspace.ClaimRiverResultsGold:FireServer()，第 4 关与第 10 关跳过
--   ⑤ 第 5 关把终点金箱 Trigger 搬到第 5 关坐标，0.5 秒后补发一次；停止时还原
--   ⑥ 收尾：到第 10 关且环境光为 (200,200,200)/(255,255,255) 且 Z > 7529.08984 → BreakJoints
--   ⑦ 重生由 CharacterAdded 接管，自动跑下一轮
--===============================================================================================
Registry.register({
    id = "farm",
    alias = "农场",
    name = "金币农场",
    desc = "逐关传送领取、自杀重生（照原脚本）",

    state = {
        loop = false,
        stages = 10,
        gap = 770,
        baseX = -51,
        baseY = 65,
        baseZ = 984,
        firstX = 160.16104125976562,
        firstY = 29.595888137817383,
        firstZ = 973.813720703125,
        silent = false,
        silentX = 70.02417755126953,
        silentY = 138.9026336669922,
        silentZ = 1371.6341552734375,
        firstWait = 1.5,
        progressTimeout = 10,
        chestStage = 5,
        chestDelay = 0.5,
        chestRetry = false,        -- 没到账才重试（实验，默认关）
        chestGuard = true,         -- 搬箱期间把血量顶住，避免接触即死
        zThreshold = 7529.08984,
        ignoreLighting = false,
        hideBlocks = false,     -- 原 toggle-hide-blocks：把 Blocks 挪到 ReplicatedStorage
        hideMap = false,        -- 原 toggle-hide-map：把地图分区挪走
        noRender = false,       -- 原 toggle-disable-rendering：关掉 3D 渲染
        claims = 0,
        deaths = 0,
    },

    init = function(c, mod)
        local st = mod.state
        local refs = {}
        mod.__refs = refs

        local token = 0
        local feet
        local respawnConn
        local deathBound
        local returnCFrame
        local triggerHome

        local baseline
        local lastSample
        local spent
        local samples = {}
        local sampleAcc = 0

        local function fmt(n)
            if type(n) ~= "number" then
                return "—"
            end
            local neg = n < 0
            local s = tostring(math.floor(math.abs(n) + 0.5))
            local out, count = "", 0
            for i = #s, 1, -1 do
                out = string.sub(s, i, i) .. out
                count = count + 1
                if count % 3 == 0 and i > 1 then
                    out = "," .. out
                end
            end
            return (neg and "-" or "") .. out
        end

        -- ---------------------------------------------------------------- 数据读取
        local function readData(name)
            local ok, value = pcall(function()
                local d = LocalPlayer:FindFirstChild("Data")
                local v = d and d:FindFirstChild(name)
                if v and type(v.Value) == "number" then
                    return v.Value
                end
                return nil
            end)
            if ok then
                return value
            end
            return nil
        end

        local function readGold()
            return readData("Gold")
        end

        local function readBlocks()
            return readData("GoldBlock")
        end

        -- ---------------------------------------------------------------- 基础动作
        local function getHRP(char)
            if not char then
                return nil
            end
            local ok, hrp = pcall(function()
                return char:FindFirstChild("HumanoidRootPart")
                    or char:WaitForChild("HumanoidRootPart", 10)
            end)
            if ok then
                return hrp
            end
            return nil
        end

        local function claim()
            local ev
            pcall(function()
                ev = workspace:FindFirstChild("ClaimRiverResultsGold")
            end)
            if not ev then
                return false
            end
            local ok = pcall(function()
                ev:FireServer()
            end)
            if ok then
                st.claims = (st.claims or 0) + 1
            end
            return ok
        end

        local function findTrigger()
            local t
            pcall(function()
                local bs = workspace:FindFirstChild("BoatStages")
                local ns = bs and bs:FindFirstChild("NormalStages")
                local te = ns and ns:FindFirstChild("TheEnd")
                local gc = te and te:FindFirstChild("GoldenChest")
                t = gc and gc:FindFirstChild("Trigger")
            end)
            if t and t:IsA("BasePart") then
                return t
            end
            return nil
        end

        -- 原脚本 Y()：第一次拿到时记下原位，停止时还原
        local triggerHomeFor
        -- ---------------------------------------------------------------- 坐标
        local function stageCFrame(n)
            if n == 1 then
                return CFrame.new(st.firstX, st.firstY, st.firstZ)
            end
            if st.silent then
                return CFrame.new(st.silentX, st.silentY, st.silentZ + (n - 2) * st.gap)
            end
            return CFrame.new(st.baseX, st.baseY, st.baseZ + (n - 1) * st.gap)
        end

        local chestWarned = false
        local chestMoves = 0
        local chestHits = 0        -- 确认金币到账的次数
        local chestMisses = 0      -- 重试完仍没到账的次数
        local chestMissWarned = false
        local chestTrusted = false   -- triggerHome 是否可信（记录时没被人为搬过）

        -- 抛物点：搬运循环里的临时停放位，避开比赛区域
        local function parkCFrame(base)
            local p = base.Position
            return CFrame.new(Vector3.new(p.X, p.Y + 600, p.Z))
        end

        local function saveTriggerHome()
            local t = findTrigger()
            if not t then
                return nil
            end
            -- 游戏可能每轮重建 GoldenChest，换了实例就重新记一次原位
            if triggerHome == nil or triggerHomeFor ~= t then
                local pos
                pcall(function()
                    pos = t.Position
                end)
                local cs = tonumber(st.chestStage) or 5
                local base = stageCFrame(cs)
                -- 如果一上手它就已经躺在关卡点上，说明上次没还原（被踢、脚本重载、崩溃）。
                -- 这种位置不能当"原位"，否则之后每轮"搬过去"都是原地不动，永不再触发。
                if pos and (pos - base.Position).Magnitude < 60 then
                    triggerHome = nil
                    chestTrusted = false
                else
                    triggerHome = t.CFrame
                    chestTrusted = true
                end
                triggerHomeFor = t
            end
            return t
        end

        -- 搬到目标点；如果它已经在目标点，先甩到高空再落回来，
        -- 保证每轮都是一次真实位移（Roblox 的 Touched 只在"开始接触"时触发）
        local function placeTrigger(trigger, target)
            local pos
            pcall(function()
                pos = trigger.Position
            end)
            if pos and (pos - target.Position).Magnitude < 2 then
                pcall(function()
                    trigger.CFrame = parkCFrame(target)
                end)
                task.wait(0.05)
            end
            local ok = pcall(function()
                trigger.CFrame = target
            end)
            if ok then
                chestMoves = chestMoves + 1
            end
            return ok
        end

        -- 主动制造一次接触：执行器提供 firetouchinterest 时最可靠，没有就靠瞬移本身
        local function forceTouch(trigger, hrp)
            local fti = rawget(_G, "firetouchinterest")
            if type(fti) ~= "function" or not trigger or not hrp then
                return false
            end
            pcall(fti, trigger, hrp, 0)
            task.wait()
            pcall(fti, trigger, hrp, 1)
            return true
        end

        local function restorePoint(base)
            if chestTrusted and triggerHome then
                return triggerHome
            end
            return parkCFrame(base)
        end

        local function restoreTrigger()
            local t = findTrigger()
            if not t then
                return false
            end
            if triggerHome then
                pcall(function()
                    t.CFrame = triggerHome
                end)
                triggerHome = nil
                triggerHomeFor = nil
                return true
            end
            return false
        end

        local function lightingOK()
            if st.ignoreLighting then
                return true
            end
            local ok, ambient = pcall(function()
                return Lighting.OutdoorAmbient
            end)
            if not ok or not ambient then
                return false
            end
            local s = tostring(ambient)
            return s == tostring(Color3.fromRGB(200, 200, 200))
                or s == tostring(Color3.fromRGB(255, 255, 255))
        end

        -- ---------------------------------------------------------------- 脚块
        local function clearFeet()
            if feet then
                pcall(function()
                    feet:Destroy()
                end)
                feet = nil
            end
        end

        local function createFeet()
            clearFeet()
            local ok, part = pcall(function()
                local p = Instance.new("Part")
                p.Name = "OnyxFeet"
                p.Size = Vector3.new(5, 1, 5)
                p.Transparency = 1
                p.CanCollide = true
                p.Anchored = true
                p.Parent = workspace
                -- 原脚本还给这块方块贴了个贴图（Decal，顶面）
                local d = Instance.new("Decal")
                d.Texture = "rbxassetid://139953968294114"
                d.Face = Enum.NormalId.Top
                d.Parent = p
                return p
            end)
            if ok and part then
                feet = part
                return part
            end
            return nil
        end

        -- ---------------------------------------------------------------- 运行状态
        local function alive(myToken)
            if not st.loop or token ~= myToken then
                return false
            end
            local char = LocalPlayer.Character
            if not char then
                return false
            end
            local hum
            pcall(function()
                hum = char:FindFirstChildOfClass("Humanoid")
            end)
            if hum and hum.Health <= 0 then
                return false
            end
            return true
        end

        -- 原脚本 m(进度值, 令牌)：等到 OtherData["Stage"..(n-1)] 的 tostring 长度 > 2
        local function waitProgress(progressValue, myToken)
            if not progressValue then
                -- 原脚本取不到就直接返回；这里让出一帧，避免 10 关挤在同一帧里发完
                task.wait()
                return
            end
            local started = os.clock()
            local limit = tonumber(st.progressTimeout) or 10
            while alive(myToken) do
                local ok, v = pcall(function()
                    return progressValue.Value
                end)
                if ok and #tostring(v) > 2 then
                    return
                end
                if os.clock() - started > limit then
                    return
                end
                task.wait(0.1)
            end
        end

        local function getProgress(n)
            local holder
            pcall(function()
                holder = LocalPlayer:FindFirstChild("OtherData")
            end)
            if not holder then
                return nil
            end
            local v
            pcall(function()
                v = holder:FindFirstChild("Stage" .. tostring(n - 1))
            end)
            return v
        end

        -- ---------------------------------------------------------------- 跑图性能选项
        -- 原脚本农场面板有 4 个 toggle，这里照原样实现前 3 个（第 4 个是静默坐标，已在上面）：
        --   hide-blocks      → 把 workspace.Blocks 挪到 ReplicatedStorage
        --   hide-map         → 把地图各分区挪走（列表与原脚本一致，含 Sand / Water）
        --   remove-texture   → 删除全图 Texture/Decal 并把材质改成 SmoothPlastic（不可逆）
        --   disable-rendering→ RunService:Set3dRenderingEnabled(false)
        local MAP_FOLDERS = {
            "Challenge", "TempStuff", "Teams", "MainTerrain", "OtherStages",
            "BlackZone", "CamoZone", "MagentaZone", "New YellerZone",
            "Really blueZone", "Really redZone", "Sand", "Water",
        }
        local hidden = {}   -- [实例] = 原父节点

        local function hideObject(obj)
            if not obj or hidden[obj] then
                return false
            end
            local parent = obj.Parent
            local rs = game:GetService("ReplicatedStorage")
            local ok = pcall(function()
                obj.Parent = rs
            end)
            if not ok then
                return false
            end
            hidden[obj] = parent
            return true
        end

        local function restoreHidden()
            for obj, parent in pairs(hidden) do
                pcall(function()
                    obj.Parent = parent
                end)
            end
            hidden = {}
        end

        local function applyHideBlocks(on)
            local blocks
            pcall(function()
                blocks = workspace:FindFirstChild("Blocks")
            end)
            if not blocks then
                return false
            end
            if on then
                return hideObject(blocks)
            end
            if hidden[blocks] ~= nil then
                local parent = hidden[blocks]
                hidden[blocks] = nil
                return (pcall(function()
                    blocks.Parent = parent
                end))
            end
            return false
        end

        local function applyHideMap(on)
            if on then
                local n = 0
                for i = 1, #MAP_FOLDERS do
                    local name = MAP_FOLDERS[i]
                    local obj
                    pcall(function()
                        obj = workspace:FindFirstChild(name)
                    end)
                    if not obj then
                        pcall(function()
                            local bs = workspace:FindFirstChild("BoatStages")
                            obj = bs and bs:FindFirstChild(name)
                        end)
                    end
                    if obj and hideObject(obj) then
                        n = n + 1
                    end
                end
                return n > 0
            end
            restoreHidden()
            return true
        end

        local function applyRender(on)
            return (pcall(function()
                RunService:Set3dRenderingEnabled(not on)
            end))
        end

        local textureRemoved = false
        local function removeTextures()
            if textureRemoved then
                return true
            end
            local ok, list = pcall(function()
                return game:GetDescendants()
            end)
            if not ok or not list then
                return false
            end
            for i = 1, #list do
                local d = list[i]
                if d:IsA("Texture") or d:IsA("Decal") then
                    pcall(function()
                        d:Destroy()
                    end)
                elseif d:IsA("BasePart") then
                    pcall(function()
                        d.Material = Enum.Material.SmoothPlastic
                    end)
                end
            end
            textureRemoved = true
            return true
        end

        -- ---------------------------------------------------------------- 单关
        -- 原脚本把「最后一关」写死为 10（领取跳过第 4、10 关，第 10 关收尾自杀）。
        -- 这里保持常量，不能跟着"关卡数"滑块变，否则把滑块调成 8 就永远不自杀了。
        local LAST_STAGE = 10

        -- 读自己的金币：判断领取到底有没有真的生效，比固定延时可靠
        local function goldNow()
            local v
            pcall(function()
                local data = LocalPlayer and LocalPlayer:FindFirstChild("Data")
                local g = data and data:FindFirstChild("Gold")
                v = g and tonumber(g.Value)
            end)
            return v
        end

        -- 搬箱并确认到账。
        -- 固定延时不可靠：角色落点、物理注册、服务器处理都会抖，
        -- 所以以「金币增加」为唯一判据，没涨就贴到角色脚下再试。
        local function runChest(trigger, char, hrp, myToken, target)
            local before = goldNow()
            if not before then
                forceTouch(trigger, hrp)
                claim()
                task.wait(0.35)
                chestHits = chestHits + 1
                return true
            end

            for attempt = 1, 6 do
                -- 第一次无论如何都试一次：角色刚落地/刚断线时 Token 可能已失效，
                -- 但这次领取仍可能被服务器接受，白白跳过会丢收益。
                if attempt > 1 and not alive(myToken) then
                    return false
                end
                if not hrp or not hrp.Parent then
                    return false
                end
                if attempt > 1 then
                    local now
                    pcall(function()
                        now = hrp.Position
                    end)
                    if now then
                        local rot
                        pcall(function()
                            rot = target - target.Position
                        end)
                        pcall(function()
                            trigger.CFrame = rot and (CFrame.new(now) * rot) or CFrame.new(now)
                        end)
                    end
                end
                forceTouch(trigger, hrp)
                claim()
                task.wait(0.35)
                local after = goldNow()
                if after and after > before then
                    chestHits = chestHits + 1
                    return true
                end
            end

            chestMisses = chestMisses + 1
            if not chestMissWarned then
                chestMissWarned = true
                c.notify("第 " .. tostring(st.chestStage) .. " 关金箱重试 6 次仍没到账，已跳过", "warning")
            end
            return false
        end

        local function perStage(char, hrp, foot, n, myToken)
            if not alive(myToken) then
                return
            end
            local progress = getProgress(n)

            -- 第 chestStage 关：把终点金箱触发点搬过来，0.5 秒后补发一次
            local cs = tonumber(st.chestStage) or 0
            if cs > 0 and n == cs then
                local trigger = saveTriggerHome()
                if trigger then
                    local target = stageCFrame(n)
                    placeTrigger(trigger, target)
                    task.spawn(function()
                        -- 保命：接触金箱的那一小段把血量顶住，避免"一碰就死"把整轮打断
                        if st.chestGuard then
                            local untilT = os.clock() + 1.6
                            task.spawn(function()
                                while os.clock() < untilT and alive(myToken) do
                                    local h
                                    pcall(function()
                                        h = char:FindFirstChildOfClass("Humanoid")
                                    end)
                                    if h and h.Health > 0 and h.Health < h.MaxHealth then
                                        pcall(function()
                                            h.Health = h.MaxHealth
                                        end)
                                    end
                                    task.wait(0.1)
                                end
                            end)
                        end

                        local before = goldNow()
                        task.wait(tonumber(st.chestDelay) or 0.5)
                        forceTouch(trigger, hrp)
                        claim()

                        -- 可选：确认到账，没涨就再来一次（每次先挪开再贴回，制造新接触）
                        if st.chestRetry then
                            for attempt = 2, 6 do
                                task.wait(0.35)
                                local after = goldNow()
                                if after and before and after > before then
                                    break
                                end
                                if not alive(myToken) then
                                    break
                                end
                                pcall(function()
                                    trigger.CFrame = parkCFrame(target)
                                end)
                                task.wait(0.05)
                                local pos
                                pcall(function()
                                    pos = hrp.Position
                                end)
                                pcall(function()
                                    trigger.CFrame = pos and CFrame.new(pos) or target
                                end)
                                forceTouch(trigger, hrp)
                                claim()
                            end
                        end

                        task.wait(0.2)
                        local after = goldNow()
                        if after and before and after > before then
                            chestHits = chestHits + 1
                        end

                        -- 领完立刻搬走：角色不要一直站在触发点里
                        if trigger.Parent then
                            pcall(function()
                                trigger.CFrame = restorePoint(target)
                            end)
                        end
                    end)
                elseif not chestWarned then
                    chestWarned = true
                    c.notify("没找到 GoldenChest.Trigger，第 " .. tostring(cs) .. " 关搬箱已跳过", "warning")
                end
            end

            -- 传送角色到关卡坐标
            pcall(function()
                hrp.CFrame = stageCFrame(n)
            end)

            -- 脚块贴在脚下 2 格
            if foot and foot.Parent then
                pcall(function()
                    foot.Position = hrp.Position - Vector3.new(0, 2, 0)
                end)
            end

            -- 节奏：第 1 关固定 1.5 秒，其余等关卡进度
            if n == 1 then
                task.wait(tonumber(st.firstWait) or 1.5)
            else
                waitProgress(progress, myToken)
            end

            if not alive(myToken) then
                return
            end

            -- 原脚本固定：第 4 关与第 10 关不领取
            if n ~= 4 and n ~= LAST_STAGE then
                claim()
            end

            -- 收尾：第 10 关、环境光匹配、Z 超过阈值 → 自杀（照原脚本）
            if n == LAST_STAGE and lightingOK() then
                task.wait(0.05)
                if alive(myToken) and hrp.Parent and hrp.Position.Z > (tonumber(st.zThreshold) or 7529.08984) then
                    pcall(function()
                        char:BreakJoints()
                    end)
                end
            end
        end

        -- ---------------------------------------------------------------- 单轮
        local function runRound(char, myToken)
            local hrp = getHRP(char)
            if not hrp then
                return
            end

            local hum
            pcall(function()
                hum = char:FindFirstChildOfClass("Humanoid")
            end)
            if deathBound ~= char and hum then
                deathBound = char
                track(hum.Died:Connect(function()
                    if st.loop then
                        st.deaths = (st.deaths or 0) + 1
                    end
                end))
            end

            local foot = createFeet()

            -- 课程只有 10 关，滑块调大也不会跑第 11 关（原脚本写死 10）
            local total = math.min(tonumber(st.stages) or LAST_STAGE, LAST_STAGE)
            for n = 1, total do
                if not alive(myToken) then
                    break
                end
                perStage(char, hrp, foot, n, myToken)
            end

            -- 原脚本只在环境光匹配时才自杀；不匹配时会停在这一轮不再重生。
            -- 这不是错误，但很容易被误解成"卡住"，所以给一次明确提示。
            if st.loop and token == myToken and not lightingOK() and not st.noSuicideWarned then
                st.noSuicideWarned = true
                Notify.push("本轮已跑完，但环境光不是 (200,200,200)/(255,255,255)，按原脚本逻辑不会自杀。若你开了「全亮」，请打开「忽略环境光判定」。", "warning")
            end

            clearFeet()
        end

        -- ---------------------------------------------------------------- 启停
        local function start()
            if st.loop then
                return true
            end
            local hrp = getHRP(LocalPlayer.Character)
            returnCFrame = hrp and hrp.CFrame or nil
            st.loop = true
            st.claims = 0
            st.deaths = 0
            st.noSuicideWarned = false
            token = token + 1
            local myToken = token

            if respawnConn then
                pcall(function()
                    respawnConn:Disconnect()
                end)
            end
            respawnConn = track(LocalPlayer.CharacterAdded:Connect(function(char)
                if not st.loop or token ~= myToken then
                    return
                end
                task.spawn(function()
                    task.wait()
                    if st.loop and token == myToken then
                        runRound(char, myToken)
                    end
                end)
            end))

            -- 原脚本：点开始立刻自杀，重生后由 CharacterAdded 接第一轮
            local char = LocalPlayer.Character
            if char then
                pcall(function()
                    char:BreakJoints()
                end)
            end
            return true
        end

        local function stop()
            if not st.loop then
                return
            end
            st.loop = false
            token = token + 1
            if respawnConn then
                pcall(function()
                    respawnConn:Disconnect()
                end)
                respawnConn = nil
            end
            clearFeet()
            restoreTrigger()
            -- 原脚本停止时会一并关掉这些显示类选项
            restoreHidden()
            applyRender(false)
            st.hideBlocks = false
            st.hideMap = false
            st.noRender = false

            -- 回到开始前的位置
            if returnCFrame then
                local saved = returnCFrame
                returnCFrame = nil
                task.spawn(function()
                    local started = os.clock()
                    local hrp
                    while not hrp and os.clock() - started < 10 do
                        hrp = getHRP(LocalPlayer.Character)
                        if not hrp then
                            task.wait(0.1)
                        end
                    end
                    if hrp then
                        pcall(function()
                            hrp.CFrame = saved
                        end)
                    end
                end)
            end
        end

        local function resetCharacter()
            local char = LocalPlayer.Character
            if not char then
                return false
            end
            return (pcall(function()
                char:BreakJoints()
            end))
        end

        mod.api = {
            start = start,
            stop = stop,
            reset = resetCharacter,
            gold = readGold,
            blocks = readBlocks,
            isRunning = function()
                return st.loop
            end,
            restoreTrigger = restoreTrigger,
            chest = function()
                return chestMoves, chestTrusted, chestWarned, chestHits, chestMisses
            end,

            -- 一次性自检：把触发点搬到脚下、领一次、看金币有没有真的增加
            chestCheck = function()
                local trigger = findTrigger()
                if not trigger then
                    return "自检失败：没找到 BoatStages.NormalStages.TheEnd.GoldenChest.Trigger"
                end
                local char = LocalPlayer and LocalPlayer.Character
                local hrp = char and char:FindFirstChild("HumanoidRootPart")
                if not hrp then
                    return "自检失败：没有角色，先进对局"
                end
                local pos
                pcall(function()
                    pos = hrp.Position
                end)
                if not pos then
                    return "自检失败：读不到角色位置"
                end
                local before = goldNow()
                local home
                pcall(function()
                    home = trigger.CFrame
                end)
                pcall(function()
                    trigger.CFrame = CFrame.new(pos)
                end)
                task.wait(0.5)
                forceTouch(trigger, hrp)
                local ok = claim()
                task.wait(1.0)
                local after = goldNow()
                local dist
                pcall(function()
                    dist = (trigger.Position - hrp.Position).Magnitude
                end)
                if home then
                    pcall(function()
                        trigger.CFrame = home
                    end)
                end
                local delta = "未知"
                if before and after then
                    delta = tostring(after - before)
                end
                return string.format(
                    "金箱自检：触发点已找到 · 距角色 %.1f 格 · 领取%s · 金币 %s → %s（增量 %s）",
                    dist or -1, ok and "已发" or "失败",
                    tostring(before), tostring(after), delta)
            end,
            triggerFound = function()
                return findTrigger() ~= nil
            end,
            hideBlocks = applyHideBlocks,
            hideMap = applyHideMap,
            render = applyRender,
            removeTextures = removeTextures,
            resetBaseline = function()
                baseline = readGold()
                lastSample = baseline
                spent = 0
                samples = {}
                sampleAcc = 0
                return baseline
            end,
            gain = function()
                local g = readGold()
                if g == nil or baseline == nil then
                    return nil
                end
                return g - baseline + spent
            end,
        }

        -- ---------------------------------------------------------------- 收益统计
        on(RunService.Heartbeat, function(dt)
            if not mod.enabled then
                return
            end
            dt = tonumber(dt) or 0
            sampleAcc = sampleAcc + dt
            if sampleAcc < 2 then
                return
            end
            sampleAcc = 0

            if refs.chest then
                refs.chest.Text = string.format("金箱搬运：%d 次 · 到账 %d / 未确认 %d%s",
                    chestMoves, chestHits, chestMisses,
                    chestTrusted and "" or "（原位不可信，改用高空停放点）")
            end

            local g = readGold()
            local b = readBlocks()

            if g == nil then
                if refs.gold then refs.gold.Text = "—" end
                if refs.gain then refs.gain.Text = "—" end
                if refs.rate then refs.rate.Text = "—" end
                if refs.hint then
                    refs.hint.Text = "读不到 Data.Gold：可能不在对局中，或该版本没有把金币同步到客户端。"
                end
                return
            end

            if baseline == nil then
                baseline = g
                lastSample = g
            end
            if refs.hint then
                refs.hint.Text = st.loop and "循环运行中…" or ""
            end

            -- 金币下降记为花费（买方块），不算亏损
            if lastSample and g < lastSample then
                spent = spent + (lastSample - g)
            end
            lastSample = g

            local now = os.clock()
            samples[#samples + 1] = { t = now, g = g }
            while #samples > 2 and now - samples[1].t > 60 do
                table.remove(samples, 1)
            end

            local rate = 0
            if #samples >= 2 then
                local first, last = samples[1], samples[#samples]
                local span = last.t - first.t
                if span > 1 then
                    rate = (last.g - first.g) / span * 60
                end
            end

            local gain = g - baseline + spent

            if refs.gold then
                refs.gold.Text = fmt(g)
            end
            if refs.blocks then
                refs.blocks.Text = b and fmt(b) or "—"
            end
            if refs.gain then
                refs.gain.Text = (gain > 0 and "+" or "") .. fmt(gain)
                if gain > 0 then
                    refs.gain.TextColor3 = Color3.fromRGB(120, 220, 150)
                elseif gain < 0 then
                    refs.gain.TextColor3 = Color3.fromRGB(232, 140, 140)
                else
                    refs.gain.TextColor3 = Color3.fromRGB(235, 236, 240)
                end
            end
            if refs.rate then
                refs.rate.Text = fmt(rate) .. " / 分钟"
            end
            if refs.claims then
                refs.claims.Text = "已发送领取：" .. tostring(st.claims or 0)
                    .. " 次 · 中途死亡 " .. tostring(st.deaths or 0) .. " 次"
            end
        end)
    end,

    enable = function(c, mod)
        if mod.api then
            mod.api.resetBaseline()
        end
    end,

    disable = function(c, mod)
        if mod.api then
            mod.api.stop()
        end
    end,

    build = function(section, ui, mod)
        local st = mod.state
        local refs = mod.__refs or {}
        mod.__refs = refs

        st.loop = false

        refs.gold = ui:Stat(section, "当前金币（Data.Gold）", "—")
        refs.blocks = ui:Stat(section, "金币方块（Data.GoldBlock）", "—")
        refs.gain = ui:Stat(section, "本次收益（含花费修正）", "—")
        refs.rate = ui:Stat(section, "收益速率（最近 60 秒）", "—")
        refs.chest = ui:Label(section, "金箱搬运：尚未执行")
        refs.claims = ui:Label(section, "已发送领取：0 次 · 中途死亡 0 次")
        refs.hint = ui:Label(section, "")

        ui:Toggle(section, "启动跑图循环（自杀重生）", false, function(on)
            if not mod.api then
                return
            end
            if on then
                mod.api.start()
                Notify.push("已启动：角色会立刻重置并开始跑图", "warning")
            else
                mod.api.stop()
                Notify.push("已停止跑图循环", "info")
            end
        end)

        ui:Slider(section, "关卡数", 5, 20, 1, st.stages, function(v)
            st.stages = v
            Store:set("farm.stages", v)
        end)

        ui:Slider(section, "关卡间距", 400, 1200, 10, st.gap, function(v)
            st.gap = v
            Store:set("farm.gap", v)
        end)

        ui:Slider(section, "首关等待（秒）", 0.2, 5, 0.1, st.firstWait, function(v)
            st.firstWait = v
            Store:set("farm.firstWait", v)
        end)

        ui:Slider(section, "进度等待上限（秒）", 1, 30, 1, st.progressTimeout, function(v)
            st.progressTimeout = v
            Store:set("farm.progressTimeout", v)
        end)

        ui:Slider(section, "搬箱关卡（0 = 不搬）", 0, 10, 1, st.chestStage, function(v)
            st.chestStage = v
            Store:set("farm.chestStage", v)
        end)

        ui:Toggle(section, "金箱：接触期间保命（防一碰就死）", st.chestGuard ~= false, function(on)
            st.chestGuard = on
            Store:set("farm.chestGuard", on)
        end)

        ui:Toggle(section, "金箱：没到账自动重试（实验）", st.chestRetry, function(on)
            st.chestRetry = on
            Store:set("farm.chestRetry", on)
        end)

        ui:Button(section, "金箱自检（测一次能否到账）", function()
            task.spawn(function()
                local msg = mod.api.chestCheck()
                Notify.push(msg, "info")
                safe(function()
                    if setclipboard then
                        setclipboard(msg)
                    end
                end)
            end)
        end)

        ui:Toggle(section, "静默坐标（改用另一组关卡点）", st.silent, function(on)
            st.silent = on
            Store:set("farm.silent", on)
        end)

        ui:Toggle(section, "隐藏方块（把 Blocks 挪走）", st.hideBlocks, function(on)
            st.hideBlocks = on
            Store:set("farm.hideBlocks", on)
            if not mod.api.hideBlocks(on) and on then
                Notify.push("找不到 workspace.Blocks", "warning")
            end
        end)

        ui:Toggle(section, "隐藏地图（含 Sand / Water）", st.hideMap, function(on)
            st.hideMap = on
            Store:set("farm.hideMap", on)
            if on and not mod.api.hideMap(true) then
                Notify.push("没找到任何地图分区", "warning")
            end
        end)

        ui:Toggle(section, "关闭 3D 渲染", st.noRender, function(on)
            st.noRender = on
            Store:set("farm.noRender", on)
            if not mod.api.render(on) then
                Notify.push("当前执行器不支持关闭渲染", "warning")
            end
        end)

        ui:Button(section, "去除全图贴图（不可逆）", function()
            if mod.api.removeTextures() then
                Notify.push("已删除全部 Texture/Decal，材质改为 SmoothPlastic。这个操作不可撤销，需重新加入服务器才恢复。", "warning")
            else
                Notify.push("执行失败", "warning")
            end
        end)

        ui:Toggle(section, "忽略环境光判定（全亮时必开）", st.ignoreLighting, function(on)
            st.ignoreLighting = on
            Store:set("farm.ignoreLighting", on)
            if on then
                Notify.push("已忽略环境光判定：每轮跑完都会自杀重生", "info")
            end
        end)

        ui:Button(section, "还原金箱位置", function()
            if mod.api and mod.api.restoreTrigger() then
                Notify.push("已把 GoldenChest.Trigger 放回原位", "info")
            else
                Notify.push("没找到金箱触发点，或没有记录过原位", "warning")
            end
        end)

        ui:Button(section, "立即重置角色", function()
            if mod.api and mod.api.reset() then
                Notify.push("角色已重置", "info")
            else
                Notify.push("角色未就绪", "warning")
            end
        end)

        ui:Button(section, "重新统计本次收益", function()
            if mod.api then
                mod.api.resetBaseline()
                Notify.push("已重新统计", "info")
            end
        end)

        ui:Label(section, "流程：逐关瞬移到关卡点 → 脚块贴到脚下 → 等 OtherData[Stage n-1] 的进度值达到 2 位以上 → 发领取请求。第 4 关和第 10 关不发。")
        ui:Label(section, "收尾靠环境光判断：只有 OutdoorAmbient 为 (200,200,200) 或 (255,255,255) 时才自杀重生。开了「全亮」会改成别的颜色，此时请打开上面的忽略开关，否则一轮跑完后不会自杀。")
        ui:Label(section, "第 5 关会把终点金箱的 Trigger 搬到当前关卡点（原脚本做法）。触发点接触后游戏可能判定「到达终点」导致角色死亡，所以默认开启「接触期间保命」；仍被秒杀就把搬箱关卡改成 0。")
    end,
})

--===============================================================================================
-- 10.6 模块：免疫团队（碰撞组冒名，绕过队伍区域限制）
-- 机制出自原脚本反隔离实现：
--   ① 用 PhysicsService 已注册的碰撞组，把角色零件的 CollisionGroup 改成「队伍组」
--   ② 站在哪个 Zone 附近，就冒充哪个队伍（Zone 中心距离最近者）
--   ③ 零件变动自动补挂，避免戴帽子/重生后失效
--   ④ 被抓回原位时用 40×6 次强制拉回 + 清速度 + GettingUp 反抗
--===============================================================================================
Registry.register({
    id = "antiiso",
    alias = "免疫",
    name = "免疫团队",
    desc = "伪造碰撞组身份，绕过队伍区域限制",

    state = {
        on = false,
        group = "Default",
        zone = "",
        parts = 0,
        trapped = 0,
    },

    init = function(c, mod)
        local st = mod.state
        local refs = {}
        mod.__refs = refs

        -- 队伍 → 碰撞组 / 区域名（原脚本 52718 起的映射表）
        local TEAMS = {
            { groups = { "MagentaPlayer" },     zones = { "MagentaZone" } },
            { groups = { "BlackPlayer" },       zones = { "BlackZone" } },
            { groups = { "CamoPlayer" },        zones = { "CamoZone" } },
            { groups = { "New YellerPlayer" },  zones = { "New YellerZone" } },
            { groups = { "Really bluePlayer" }, zones = { "Really blueZone", "ReallyblueZone" } },
            { groups = { "Really redPlayer" },  zones = { "Really redZone", "ReallyredZone" } },
            { groups = { "WhitePlayer", "Default" }, zones = { "WhiteZone" } },
        }

        local DEFAULT_GROUP = "Default"
        local ZONE_MARGIN   = 4      -- 判定"在盒内"时四周放宽的格数
        local BEAT_GAP      = 0.1    -- 心跳节流
        local LIFT          = 0.5    -- 拉回时抬高
        local PULL_DIST     = 2      -- 偏离超过此距离就拉回
        local RETRY         = 40     -- 防排出外层重试
        local INNER         = 6      -- 内层循环

        local groupIndex
        local zoneCache = {}
        local trackedChar
        local lastBeat = 0
        local spawnConn
        local partConn
        local lockConns = {}
        local lockScanner

        local function isCFrame(v)
            if typeof then
                return typeof(v) == "CFrame"
            end
            return type(v) == "table" and v.Position ~= nil
        end

        -- 查询游戏已注册的碰撞组（不区分大小写），并缓存
        local function registeredGroup(name)
            if type(name) ~= "string" or name == "" then
                return nil
            end
            if not groupIndex then
                groupIndex = {}
                groupIndex[string.lower(DEFAULT_GROUP)] = DEFAULT_GROUP
                local ps = game:GetService("PhysicsService")
                local ok, list = pcall(function()
                    return ps:GetRegisteredCollisionGroups()
                end)
                if ok and type(list) == "table" then
                    for i = 1, #list do
                        local item = list[i]
                        local n = type(item) == "table" and (item.name or item.Name) or nil
                        if type(n) == "string" and n ~= "" then
                            groupIndex[string.lower(n)] = n
                        end
                    end
                end
            end
            return groupIndex[string.lower(name)]
        end

        -- 一个队伍可能有多个候选组名，取第一个真实存在的
        local function pickGroup(team)
            for i = 1, #team.groups do
                local real = registeredGroup(team.groups[i])
                if real then
                    return real
                end
            end
            return DEFAULT_GROUP
        end

        local function setPartGroup(part, group)
            if not part or not part:IsA("BasePart") then
                return false
            end
            local ok = pcall(function()
                part.CollisionGroup = group
            end)
            if ok then
                return true
            end
            return (pcall(function()
                game:GetService("PhysicsService"):SetPartCollisionGroup(part, group)
            end))
        end

        local function applyTree(inst, group)
            if not inst then
                return 0
            end
            local ok, list = pcall(function()
                return inst:GetDescendants()
            end)
            if not ok or not list then
                return 0
            end
            local n = 0
            for i = 1, #list do
                local d = list[i]
                if d:IsA("BasePart") then
                    if setPartGroup(d, group) then
                        n = n + 1
                    end
                end
            end
            return n
        end

        -- ---------------------------------------------------------------- 区域索引
        -- 旧写法每个心跳都调 workspace:FindFirstChild(name, true)（递归全图搜索）：
        --   8 个区域 × 每 0.1 秒 × 2 处调用 ≈ 每秒 160 次全图遍历，
        --   而且"没找到"的结果不会被缓存，区域不存在时会一直扫，直接把主线程拖死。
        -- 现在改成：
        --   ① 先查 workspace 直系子节点（很便宜）；
        --   ② 只有确实缺的时候才做一次全图遍历，且多个区域共用同一次遍历；
        --   ③ 全图遍历有退避：5s → 10s → 20s → 40s → 60s 封顶；
        --   ④ 找到结果挂 3 秒缓存，期间完全不查。
        local ZONE_TTL = 3          -- 命中后的缓存时间（秒）
        local SCAN_MIN = 5          -- 全图遍历最小间隔
        local SCAN_MAX = 60         -- 退避上限
        local MISS_LIMIT = 3        -- 连续扫不到就彻底停扫，避免在没队伍区域的地图里反复扫

        local zoneKeys = {}         -- { low = 小写名, real = 原始名 }
        local zoneIndex = {}        -- 小写名 → BasePart
        local zoneStamp = -1e9
        local fullScanAt = -1e9
        local fullScanGap = SCAN_MIN
        local missStreak = 0
        local zoneMiss = true

        do
            local seen = {}
            for i = 1, #TEAMS do
                local team = TEAMS[i]
                for j = 1, #team.zones do
                    local real = team.zones[j]
                    local low = string.lower(real)
                    if not seen[low] then
                        seen[low] = true
                        zoneKeys[#zoneKeys + 1] = { low = low, real = real }
                    end
                end
            end
        end

        local zoneCountCache = -1

        local function countZones()
            local n = 0
            for i = 1, #zoneKeys do
                local z = zoneIndex[zoneKeys[i].low]
                if z and z.Parent then
                    n = n + 1
                end
            end
            zoneMiss = (n == 0)
            zoneCountCache = n
            return n
        end

        -- 只做一次有界遍历，把所有候选名一次填进去。
        -- 原来直接 workspace:GetDescendants()，在方块多的地图上要生成几万个元素的数组，
        -- 单次可达数十毫秒（实测这一项单次峰值 92ms）。改成按层 BFS + 节点预算 + 找齐即停。
        local SCAN_BUDGET = 3000   -- 单次最多访问的节点数
        local SCAN_DEPTH = 4       -- 最多往下几层

        local function fullScan()
            local want = {}
            local remain = 0
            for i = 1, #zoneKeys do
                local low = zoneKeys[i].low
                if not zoneIndex[low] then
                    want[low] = true
                    remain = remain + 1
                end
            end
            if remain == 0 then
                return
            end

            local queue = { { workspace, 0 } }
            local head = 1
            local visited = 0
            while head <= #queue and visited < SCAN_BUDGET and remain > 0 do
                local node, depth = queue[head][1], queue[head][2]
                head = head + 1
                local ok, kids = pcall(function()
                    return node:GetChildren()
                end)
                if ok and kids then
                    for i = 1, #kids do
                        local d = kids[i]
                        visited = visited + 1
                        local low = string.lower(d.Name)
                        if want[low] and not zoneIndex[low]
                            and (d:IsA("BasePart") or d:IsA("Model")) then
                            zoneIndex[low] = d
                            want[low] = nil
                            remain = remain - 1
                        end
                        if depth < SCAN_DEPTH and (d:IsA("Folder") or d:IsA("Model")) then
                            queue[#queue + 1] = { d, depth + 1 }
                        end
                    end
                end
            end
        end

        local function ensureZoneIndex(force)
            local now = os.clock()
            if force then
                missStreak = 0   -- 手动检查时允许重新扫
            end
            if not force and now - zoneStamp < ZONE_TTL then
                return
            end
            zoneStamp = now

            -- ① 直系子节点先查（便宜）
            local missing = false
            for i = 1, #zoneKeys do
                local key = zoneKeys[i]
                local cur = zoneIndex[key.low]
                if not (cur and cur.Parent) then
                    local hit
                    pcall(function()
                        hit = workspace:FindFirstChild(key.real)
                    end)
                    if hit and (hit:IsA("BasePart") or hit:IsA("Model")) then
                        zoneIndex[key.low] = hit
                    else
                        missing = true
                    end
                end
            end

            -- ② 确实缺才做全图遍历，带退避
            if missing and missStreak < MISS_LIMIT and now - fullScanAt >= fullScanGap then
                fullScanAt = now
                fullScan()
                local n = countZones()
                if n == 0 then
                    missStreak = missStreak + 1
                    fullScanGap = math.min(fullScanGap * 2, SCAN_MAX)
                else
                    missStreak = 0
                    fullScanGap = SCAN_MIN
                end
            end

            countZones()
        end

        local function zoneOf(name)
            local z = zoneIndex[string.lower(name)]
            if z and z.Parent then
                return z
            end
            return nil
        end

        -- 区域可能是 BasePart 或 Model：统一解析成 (CFrame, Size)
        local function zoneBox(z)
            if not z then
                return nil
            end
            if z:IsA("BasePart") then
                return z.CFrame, z.Size
            end
            if z:IsA("Model") then
                local ok, cf, size = pcall(function()
                    return z:GetBoundingBox()
                end)
                if ok and cf and size then
                    return cf, size
                end
            end
            return nil
        end

        -- Model 的 GetBoundingBox 每调一次都要算整棵子树的包围盒，很贵。
        -- 队伍区域是静态的，缓存 1 秒足够，避免每 0.1 秒对 8 个区域各算一次。
        local geomCache = {}
        local GEOM_TTL = 1.0

        local function zoneGeom(z)
            if not z then
                return nil
            end
            local now = os.clock()
            local e = geomCache[z]
            if e and (now - e.t) < GEOM_TTL then
                return e.cf, e.size
            end
            local cf, size = zoneBox(z)
            if not cf then
                geomCache[z] = nil
                return nil
            end
            geomCache[z] = { cf = cf, size = size, t = now }
            return cf, size
        end

        -- 找最近的 Zone，返回该区域的队伍组
        local function nearestGroup(pos)
            ensureZoneIndex(false)
            local best, bestGroup, bestZone = math.huge, DEFAULT_GROUP, ""
            if zoneMiss then
                return bestGroup, bestZone
            end
            for i = 1, #TEAMS do
                local team = TEAMS[i]
                for j = 1, #team.zones do
                    local zone = zoneOf(team.zones[j])
                    local cf = zone and zoneGeom(zone)
                    if cf then
                        local d = (cf.Position - pos).Magnitude
                        if d < best then
                            best = d
                            bestGroup = pickGroup(team)
                            bestZone = team.zones[j]
                        end
                    end
                end
            end
            return bestGroup, bestZone
        end

        -- 点是否落在任一 Zone 盒内（放宽 4 格）
        local function inAnyZone(pos)
            if zoneMiss then
                return false
            end
            for i = 1, #TEAMS do
                local team = TEAMS[i]
                for j = 1, #team.zones do
                    local zone = zoneOf(team.zones[j])
                    local cf, size = zoneGeom(zone)
                    if cf then
                        local ok, localPos = pcall(function()
                            return cf:PointToObjectSpace(pos)
                        end)
                        if ok and localPos then
                            local half = size * 0.5
                            if math.abs(localPos.X) <= half.X + ZONE_MARGIN
                                and math.abs(localPos.Y) <= half.Y + ZONE_MARGIN
                                and math.abs(localPos.Z) <= half.Z + ZONE_MARGIN then
                                return true
                            end
                        end
                    end
                end
            end
            return false
        end

        local function getHRP(char)
            if not char then
                return nil
            end
            return char:FindFirstChild("HumanoidRootPart")
        end

        local function trackChar(char)
            if partConn then
                pcall(function()
                    partConn:Disconnect()
                end)
                partConn = nil
            end
            trackedChar = char
            if not char then
                return
            end
            partConn = track(char.DescendantAdded:Connect(function(inst)
                if not st.on then
                    return
                end
                if inst:IsA("BasePart") then
                    setPartGroup(inst, st.group or DEFAULT_GROUP)
                end
            end))
        end

        local lastPos
        local appliedZoneCount = -1   -- 上次真正计算时看到的区域数量
        local STILL_DIST = 3     -- 位移小于 3 格视为没动，不重算区域

        local function update(force)
            local char = LocalPlayer.Character
            local hrp = getHRP(char)
            if not hrp then
                return false
            end
            if char ~= trackedChar then
                st.group = DEFAULT_GROUP
                trackChar(char)
                force = true
            end

            -- 索引本身有 3 秒 TTL，这里只是廉价地看一眼；区域数量跟上次真正算过的不一样
            -- 就强制重算，否则"站着不动时新开了队伍区域"会一直识别不到。
            ensureZoneIndex(false)
            if appliedZoneCount ~= zoneCountCache then
                force = true
            end

            local pos = hrp.Position
            if not force and lastPos and (pos - lastPos).Magnitude < STILL_DIST then
                -- 站着没动、区域也没变：跳过这次计算
                return false
            end
            lastPos = pos

            local group, zoneName = nearestGroup(pos)
            if not force and st.group == group then
                st.zone = zoneName
                appliedZoneCount = zoneCountCache
                return false
            end
            st.group = group
            st.zone = zoneName
            appliedZoneCount = zoneCountCache
            st.parts = applyTree(char, group)
            return true
        end

        local saveTick = 0
        local function saveSpot()
            if zoneMiss then
                return
            end
            saveTick = saveTick + 1
            if saveTick % 3 ~= 0 then     -- 约 0.3 秒记一次，够用
                return
            end
            local hrp = getHRP(LocalPlayer.Character)
            if hrp and inAnyZone(hrp.Position) then
                st.savedCFrame = hrp.CFrame
            end
        end

        local function lookAt(cf, fallback)
            if not isCFrame(cf) then
                return nil
            end
            local pos = cf.Position + Vector3.new(0, LIFT, 0)
            local look = cf.LookVector
            local dir = Vector3.new(look.X, 0, look.Z)
            if dir.Magnitude <= 0.001 and isCFrame(fallback) then
                local l2 = fallback.LookVector
                dir = Vector3.new(l2.X, 0, l2.Z)
            end
            if dir.Magnitude <= 0.001 then
                dir = Vector3.new(0, 0, -1)
            end
            return CFrame.lookAt(pos, pos + dir.Unit, Vector3.new(0, 1, 0))
        end

        -- 被强制传走时的反抗：连续把角色拉回记录点
        local function pullBack(char)
            local saved = st.savedCFrame
            if not char or not isCFrame(saved) then
                return
            end
            task.spawn(function()
                for i = 1, RETRY do
                    if not st.on or not char.Parent then
                        return
                    end
                    local hrp = char:FindFirstChild("HumanoidRootPart")
                    if hrp then
                        local hum = char:FindFirstChildOfClass("Humanoid")
                        task.wait(0.1)
                        local target = lookAt(saved, hrp.CFrame)
                        if not target then
                            return
                        end
                        if hum then
                            hum.PlatformStand = false
                            hum.AutoRotate = true
                        end
                        hrp.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
                        hrp.AssemblyAngularVelocity = Vector3.new(0, 0, 0)
                        hrp.CFrame = target
                        for _ = 1, INNER do
                            if not char.Parent or not hrp.Parent then
                                return
                            end
                            hrp.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
                            hrp.AssemblyAngularVelocity = Vector3.new(0, 0, 0)
                            if (hrp.Position - target.Position).Magnitude >= PULL_DIST
                                or hrp.CFrame.UpVector:Dot(Vector3.new(0, 1, 0)) < 0.98 then
                                hrp.CFrame = target
                            end
                            if hum then
                                hum.PlatformStand = false
                                pcall(function()
                                    hum:ChangeState(Enum.HumanoidStateType.GettingUp)
                                end)
                            end
                            task.wait(0.05)
                        end
                        update(true)
                        return
                    end
                    task.wait(0.1)
                end
            end)
        end

        -- 隔离陷阱：模型名 Lock、零件名 Part，碰到角色后代即触发
        local function hookLock(lock)
            if not lock or #lockConns > 60 then
                return
            end
            local ok, parts = pcall(function()
                return lock:GetDescendants()
            end)
            if not ok or not parts then
                return
            end
            for i = 1, #parts do
                local d = parts[i]
                if d:IsA("BasePart") and d.Name == "Part" then
                    lockConns[#lockConns + 1] = track(d.Touched:Connect(function(hit)
                        local char = LocalPlayer.Character
                        if not st.on or not char then
                            return
                        end
                        if hit and hit:IsDescendantOf(char) then
                            st.trapped = st.trapped + 1
                            c.notify("触发「Lock」隔离陷阱", "warning")
                        end
                    end))
                    if #lockConns > 60 then
                        return
                    end
                end
            end
        end

        -- 有界遍历找 Lock 模型：原来是整图 GetDescendants，方块多的地图上启动会卡一下
        local LOCK_DEPTH = 6
        local LOCK_BUDGET = 5000

        local function scanLocks()
            local queue = { { workspace, 0 } }
            local head = 1
            local visited = 0
            while head <= #queue and visited < LOCK_BUDGET do
                local node, depth = queue[head][1], queue[head][2]
                head = head + 1
                local ok, kids = pcall(function()
                    return node:GetChildren()
                end)
                if ok and kids then
                    for i = 1, #kids do
                        local d = kids[i]
                        visited = visited + 1
                        if d.Name == "Lock" and d:IsA("Model") then
                            hookLock(d)
                            if #lockConns > 60 then
                                return
                            end
                        elseif depth < LOCK_DEPTH and (d:IsA("Model") or d:IsA("Folder")) then
                            queue[#queue + 1] = { d, depth + 1 }
                        end
                    end
                end
            end
        end

        -- 同上：st.on 是持久化的界面状态，不能拿它判断"是否已经连接过"
        local running = false

        local function start()
            if running then
                return true
            end
            running = true
            st.on = true
            st.savedCFrame = nil
            groupIndex = nil
            zoneCache = {}

            local char = LocalPlayer.Character
            trackChar(char)
            update(true)
            saveSpot()

            spawnConn = track(LocalPlayer.CharacterAdded:Connect(function(newChar)
                if not st.on then
                    return
                end
                st.group = DEFAULT_GROUP
                trackChar(newChar)
                -- 不要用 hrp 是否存在来决定要不要拉回：
                -- CharacterAdded 触发时 Character 里往往还没有 HumanoidRootPart，
                -- 原脚本是无条件调用，由内部循环最多等 4 秒把角色抓回来。
                pullBack(newChar)
            end))

            if lockScanner then
                pcall(function()
                    lockScanner:Disconnect()
                end)
            end
            lockScanner = track(workspace.DescendantAdded:Connect(function(inst)
                -- 先比名字（字符串比较很便宜），命中后再 IsA，避免每个新方块都做类型判断
                if st.on and inst.Name == "Lock" and inst:IsA("Model") then
                    hookLock(inst)
                end
            end))
            scanLocks()

            return true
        end

        local function stop()
            if not running then
                return
            end
            running = false
            st.on = false
            if spawnConn then
                pcall(function()
                    spawnConn:Disconnect()
                end)
                spawnConn = nil
            end
            if partConn then
                pcall(function()
                    partConn:Disconnect()
                end)
                partConn = nil
            end
            if lockScanner then
                pcall(function()
                    lockScanner:Disconnect()
                end)
                lockScanner = nil
            end
            for i = #lockConns, 1, -1 do
                pcall(function()
                    lockConns[i]:Disconnect()
                end)
                lockConns[i] = nil
            end
            st.group = DEFAULT_GROUP
            st.zone = ""
            st.parts = 0
            applyTree(LocalPlayer.Character, DEFAULT_GROUP)
            trackedChar = nil
        end

        mod.api = {
            start = start,
            stop = stop,
            refresh = function()
                update(true)
                saveSpot()
            end,
            status = function()
                return st.group, st.zone, st.parts
            end,
            inZone = function()
                local hrp = getHRP(LocalPlayer.Character)
                return hrp and inAnyZone(hrp.Position) or false
            end,
            -- 区域对象找到了几个（0 = 这个地图没有队伍区域，模块自然不会做任何事）
            zones = function()
                ensureZoneIndex(true)
                return countZones()
            end,
        }

        on(RunService.Heartbeat, function()
            if not st.on or not mod.enabled then
                return
            end
            local now = os.clock()
            if now - lastBeat < BEAT_GAP then
                return
            end
            lastBeat = now
            update(false)
            saveSpot()
        end)
    end,

    enable = function(c, mod)
        if mod.state.on and mod.api then
            mod.api.start()
        end
    end,

    disable = function(c, mod)
        if mod.api then
            mod.api.stop()
        end
    end,

    build = function(section, ui, mod)
        local st = mod.state
        local refs = mod.__refs or {}
        mod.__refs = refs

        refs.group = ui:Stat(section, "当前伪装队伍组", st.group or "—")
        refs.zone = ui:Label(section, "所在区域：—")
        refs.parts = ui:Label(section, "已接管零件：0")
        refs.zones = ui:Label(section, "区域对象：未扫描")

        local function refreshZones()
            if not mod.api then
                return
            end
            local n = mod.api.zones()
            if refs.zones then
                refs.zones.Text = (n == 0)
                    and "区域对象：0 个（这个地图没有队伍区域，开启后什么都不会发生）"
                    or string.format("区域对象：%d 个", n)
            end
        end

        ui:Button(section, "检查区域对象（排查用）", refreshZones)

        ui:Toggle(section, "开启免疫（碰撞组冒名）", st.on, function(on)
            if not mod.api then
                return
            end
            if on then
                mod.api.start()
                refreshZones()
                Notify.push("已开启：角色会按所在区域伪装成对应队伍", "success")
            else
                mod.api.stop()
                Notify.push("已关闭，碰撞组已还原", "info")
            end
        end)

        ui:Button(section, "立即强制刷新", function()
            if mod.api then
                mod.api.refresh()
                Notify.push("已按当前位置重新判定", "info")
            end
        end)

        ui:Button(section, "重置陷阱计数", function()
            st.trapped = 0
        end)

        ui:Label(section, "原理：把角色零件的碰撞组改成游戏已注册的队伍组名，使区域限制判定把你当成该队成员。")
        ui:Label(section, "提示：碰撞组必须由游戏服务端注册过才生效；若显示「Default」说明附近没有可识别的区域。")
    end,
})

--===============================================================================================
-- 10.7 模块：反气球（识别并清除气球 / 降落伞）
-- 按原脚本实现（ReSwift.clean.lua 53106–53235，开关 54709）：
--   · 只认三个方块名，且方块身上必须挂着对应子对象（= 已充气）才删：
--       ParachuteBlock → "Parachute" / BalloonBlock → "BalloonPart" / BalloonStarBlock → "BalloonPart"
--   · 范围只有两层：workspace.Blocks → 玩家文件夹 → 方块，不递归。
--   · 每个方块只处理一次（seen 弱表）；还没充气的，靠 ChildAdded 等它充气那一刻。
--   · 攒 0.05 秒合并成一批，一次 QueueBlocksRequest:FireServer({{方块}, ...})。
--   · 跳过自己；开了「同队不动」再跳过队友，判断依据是方块所在文件夹的名字。
--   原脚本只有这一条通道，找不到 remote 时静默返回。
--===============================================================================================
Registry.register({
    id = "noballoon",
    alias = "反气球",
    name = "反气球",
    desc = "识别并清除气球与降落伞",

    state = {
        on = false,
        whitelistTeam = false,
        sent = 0,
        found = 0,
        mode = "local",    -- local = 本地清除（默认，实测唯一有效）；delete / queue 为服务器通道
    },

    init = function(c, mod)
        local st = mod.state
        local refs = {}
        mod.__refs = refs

        -- 方块名 → 充气后长出来的子对象名（原版的对照表）
        local CHILD = {
            ParachuteBlock   = "Parachute",
            BalloonBlock     = "BalloonPart",
            BalloonStarBlock = "BalloonPart",
        }
        local BATCH_DELAY = 0.05
        local MAX_LINKS = 2000

        local MODE_LABEL = {
            ["local"] = "本地清除（只对你生效）",
            delete = "删除工具（DeleteTool.RF）",
            queue = "队列（QueueBlocksRequest）",
        }

        local links = {}
        local pending = {}
        local waiting = false
        local seen = setmetatable({}, { __mode = "k" })
        local current = {}

        local function refreshSent()
            if refs.sent then
                refs.sent.Text = tostring(st.sent or 0)
            end
            if refs.state then
                refs.state.Text = string.format("本次识别 %d 个 · 通道：%s",
                    tonumber(st.found) or 0,
                    MODE_LABEL[st.mode or "local"] or tostring(st.mode))
            end
        end
        mod.__refreshSent = refreshSent

        -- 原版 b3()：ReplicatedStorage → InputLocalScript → QueueBlocksRequest
        local function getQueueRemote()
            local ok, rs = pcall(function()
                return game:GetService("ReplicatedStorage")
            end)
            if not ok or not rs then
                return nil
            end
            local holder = rs:FindFirstChild("InputLocalScript")
            return holder and holder:FindFirstChild("QueueBlocksRequest") or nil
        end

        -- 原版 n3()：跳过自己；开了白名单再跳过队友
        local function isProtected(playerName)
            if not playerName then
                return true
            end
            if playerName == LocalPlayer.Name then
                return true
            end
            if not st.whitelistTeam then
                return false
            end
            local plr
            pcall(function()
                plr = Players:FindFirstChild(playerName)
            end)
            return plr ~= nil and plr.Team ~= nil and plr.Team == LocalPlayer.Team
        end

        -- ---------------------------------------------------------------- 发送通道
        -- 实测结论（两条都试过）：
        --   ① QueueBlocksRequest 只发 {方块} → 服务器静默丢弃（它要 10 字段的绑定记录）。
        --   ② DeleteTool.RF:InvokeServer(别人的方块) → 服务器拒绝，方块不动。
        -- 也就是说"删别人的方块"在服务器侧被封死了，任何请求都改不了别人的世界。
        -- 唯一有效的是本地清除：只在自己客户端 Destroy，自己看不到、不渲染、不掉帧，
        --   但服务器和别人那边的气球仍在（它们的作用也继续存在）。
        local function normName(s)
            return (string.lower(tostring(s)):gsub("[%s%-_]", ""))
        end

        local function findDeleteRF()
            local containers = {}
            local bp
            pcall(function()
                bp = LocalPlayer:FindFirstChild("Backpack")
            end)
            if bp then
                containers[#containers + 1] = bp
            end
            if LocalPlayer.Character then
                containers[#containers + 1] = LocalPlayer.Character
            end
            for i = 1, #containers do
                local ok, kids = pcall(function()
                    return containers[i]:GetChildren()
                end)
                if ok and kids then
                    for j = 1, #kids do
                        local t = kids[j]
                        if t:IsA("Tool") and string.find(normName(t.Name), "delete", 1, true) then
                            local rf
                            pcall(function()
                                rf = t:FindFirstChild("RF")
                            end)
                            if rf then
                                return rf
                            end
                        end
                    end
                end
            end
            return nil
        end

        local function sendViaQueue(list)
            local ev = getQueueRemote()
            if not ev then
                return 0
            end
            local payload = {}
            for i = 1, #list do
                if list[i] and list[i].Parent then
                    payload[#payload + 1] = { list[i] }
                end
            end
            if #payload == 0 then
                return 0
            end
            local ok = pcall(function()
                ev:FireServer(payload)
            end)
            return ok and #payload or 0
        end

        local function sendViaDelete(list)
            local rf = findDeleteRF()
            if not rf then
                return 0
            end
            local n = 0
            for i = 1, #list do
                local b = list[i]
                if b and b.Parent then
                    local ok = pcall(function()
                        if rf:IsA("RemoteFunction") then
                            rf:InvokeServer(b)
                        else
                            rf:FireServer(b)
                        end
                    end)
                    if ok then
                        n = n + 1
                    end
                    task.wait(0.02)
                end
            end
            return n
        end

        -- 本地清除：只在自己的客户端销毁，服务器和别人不受影响
        local function sendViaLocal(list)
            local n = 0
            for i = 1, #list do
                local b = list[i]
                if b and b.Parent then
                    local ok = pcall(function()
                        b:Destroy()
                    end)
                    if ok then
                        n = n + 1
                    end
                end
            end
            return n
        end

        -- 攒批发送：默认本地清除（实测唯一有效）；可选删除工具 / 队列
        local function flush()
            local batch = pending
            pending = {}
            waiting = false
            local list = {}
            for i = 1, #batch do
                local b = batch[i]
                if b and b.Parent then
                    list[#list + 1] = b
                end
            end
            if #list == 0 then
                return
            end

            local mode = st.mode or "local"
            local n = 0
            if mode == "queue" then
                n = sendViaQueue(list)
            elseif mode == "delete" then
                n = sendViaDelete(list)
            else
                n = sendViaLocal(list)
            end

            -- 走服务器通道但方块没消失 → 判定服务器不接受，降为本地清除
            if (n or 0) > 0 and mode ~= "local" then
                local sample = list[1]
                task.delay(1, function()
                    if st.on and st.mode == mode and sample and sample.Parent then
                        st.mode = "local"
                        refreshSent()
                        c.notify("服务器不接受删除，已改为本地清除（只对你生效）", "warning")
                        local rest = {}
                        for i = 1, #list do
                            local b = list[i]
                            if b and b.Parent then
                                rest[#rest + 1] = b
                            end
                        end
                        if #rest > 0 then
                            sendViaLocal(rest)
                            st.sent = (st.sent or 0) + #rest
                            refreshSent()
                        end
                    end
                end)
            end

            if (n or 0) > 0 then
                st.sent = (st.sent or 0) + n
                refreshSent()
            end
        end


        -- 原版 b3()：入队，0.05 秒内合并
        local function enqueue(block)
            if not st.on or not block or not block.Parent then
                return
            end
            local folder = block.Parent
            if not folder or isProtected(folder.Name) then
                return
            end
            pending[#pending + 1] = block
            if not waiting then
                waiting = true
                task.delay(BATCH_DELAY, flush)
            end
        end

        -- 原版 L()：看一个方块
        local function inspect(block)
            if not block then
                return
            end
            local childName = CHILD[block.Name]
            if not childName or seen[block] then
                return
            end
            seen[block] = true
            current[#current + 1] = block
            -- 已经充气：直接入队
            if block:FindFirstChild(childName) then
                enqueue(block)
            end
            -- 还没充气：等子对象出现的那一刻
            if #links < MAX_LINKS then
                links[#links + 1] = track(block.ChildAdded:Connect(function(ch)
                    if ch.Name == childName then
                        enqueue(block)
                    end
                end))
            end
        end

        -- 原版 r()：扫一个玩家文件夹（方块都在这一层）
        local function scanFolder(folder)
            if not folder then
                return
            end
            local ok, kids = pcall(function()
                return folder:GetChildren()
            end)
            if ok and kids then
                for i = 1, #kids do
                    inspect(kids[i])
                end
            end
            if #links < MAX_LINKS then
                links[#links + 1] = track(folder.ChildAdded:Connect(inspect))
            end
        end

        local function reset()
            for i = #links, 1, -1 do
                pcall(function()
                    links[i]:Disconnect()
                end)
            end
            links = {}
            pending = {}
            waiting = false
            seen = setmetatable({}, { __mode = "k" })
            current = {}
        end

        local function stop()
            st.on = false
            reset()
            st.found = 0
            refreshSent()
        end

        -- 原版 Q()：从 workspace.Blocks 起扫两层
        local function start()
            local blocks
            pcall(function()
                blocks = workspace:FindFirstChild("Blocks")
            end)
            if not blocks then
                return false
            end

            reset()
            st.on = true

            -- 默认本地清除；手动选过服务器通道就尊重，但缺工具时回落
            if not st.mode then
                st.mode = "local"
            end
            if st.mode == "delete" and not findDeleteRF() then
                st.mode = getQueueRemote() and "queue" or "local"
            elseif st.mode == "queue" and not getQueueRemote() then
                st.mode = findDeleteRF() and "delete" or "local"
            end

            local ok, folders = pcall(function()
                return blocks:GetChildren()
            end)
            if ok and folders then
                for i = 1, #folders do
                    scanFolder(folders[i])
                end
            end

            links[#links + 1] = track(blocks.ChildAdded:Connect(function(folder)
                if st.on then
                    scanFolder(folder)
                end
            end))

            st.found = #current
            refreshSent()
            return true
        end

        -- 只读诊断：先把真实结构摊开，再按原版规则识别，全程不改任何东西
        local function scan()
            local out = {}
            local blocks
            pcall(function()
                blocks = workspace:FindFirstChild("Blocks")
            end)
            if not blocks then
                out[1] = { text = "× workspace.Blocks 不存在（不在对局里？）", info = true }
                return out
            end

            -- 通道到底在不在
            local holder
            pcall(function()
                holder = game:GetService("ReplicatedStorage"):FindFirstChild("InputLocalScript")
            end)
            local ev = holder and holder:FindFirstChild("QueueBlocksRequest")
            if not holder then
                out[#out + 1] = { text = "× 通道：ReplicatedStorage 下没有 InputLocalScript", info = true }
            elseif not ev then
                out[#out + 1] = { text = "× 通道：InputLocalScript 下没有 QueueBlocksRequest", info = true }
            else
                out[#out + 1] = { text = "√ 通道：QueueBlocksRequest（" .. tostring(ev.ClassName) .. "）", info = true }
            end

            out[#out + 1] = {
                text = "白名单同队不动：" .. (st.whitelistTeam and "开（队友的气球会被跳过）" or "关"),
                info = true,
            }

            local ok, folders = pcall(function()
                return blocks:GetChildren()
            end)
            if not ok or not folders then
                return out
            end

            -- 顶层直接就是方块？说明结构和原版假设不一样
            local direct = 0
            for i = 1, #folders do
                if CHILD[folders[i].Name] then
                    direct = direct + 1
                end
            end
            if direct > 0 then
                out[#out + 1] = {
                    text = string.format("! Blocks 下有 %d 个对象本身就是气球方块，不是玩家文件夹", direct),
                    info = true,
                }
            end

            -- 每个玩家文件夹里面到底有什么
            for i = 1, #folders do
                local folder = folders[i]
                local kids
                local ok2 = pcall(function()
                    kids = folder:GetChildren()
                end)
                if ok2 and kids and #kids > 0 then
                    local tally, order = {}, {}
                    for j = 1, #kids do
                        local nm = tostring(kids[j].Name)
                        if not tally[nm] then
                            tally[nm] = 0
                            order[#order + 1] = nm
                        end
                        tally[nm] = tally[nm] + 1
                    end
                    local parts = {}
                    for j = 1, math.min(#order, 6) do
                        parts[#parts + 1] = string.format("%s×%d", order[j], tally[order[j]])
                    end
                    out[#out + 1] = {
                        text = string.format("%s · %d 个（%s%s）", tostring(folder.Name), #kids,
                            table.concat(parts, ", "), #order > 6 and " …" or ""),
                        info = true,
                    }
                end
            end

            -- 按原版规则列出候选气球
            for i = 1, #folders do
                local folder = folders[i]
                local ok2, kids = pcall(function()
                    return folder:GetChildren()
                end)
                if ok2 and kids then
                    for j = 1, #kids do
                        local block = kids[j]
                        if block and block.Parent then
                            local childName = CHILD[block.Name]
                            if childName then
                                local inflated = block:FindFirstChild(childName) ~= nil
                                local tag
                                if isProtected(folder.Name) then
                                    tag = (folder.Name == LocalPlayer.Name) and "自己·跳过" or "同队·跳过"
                                elseif inflated then
                                    tag = "已充气（会删）"
                                else
                                    tag = "未充气（不删）"
                                end
                                out[#out + 1] = {
                                    text = string.format("%s/%s · %s",
                                        tostring(folder.Name), tostring(block.Name), tag),
                                    inflated = inflated,
                                    block = block,
                                }
                            end
                        end
                    end
                end
            end
            st.found = #out
            refreshSent()
            return out
        end

        -- 找一个目标：优先别人（实际用途），没有就自己
        local function pickTarget()
            local blocks
            pcall(function()
                blocks = workspace:FindFirstChild("Blocks")
            end)
            if not blocks then
                return nil
            end
            local ok, folders = pcall(function()
                return blocks:GetChildren()
            end)
            if not ok or not folders then
                return nil
            end
            for pass = 1, 2 do
                for i = 1, #folders do
                    local folder = folders[i]
                    local usable
                    if pass == 1 then
                        usable = not isProtected(folder.Name)
                    else
                        usable = folder.Name == LocalPlayer.Name
                    end
                    if usable then
                        local ok2, kids = pcall(function()
                            return folder:GetChildren()
                        end)
                        if ok2 and kids then
                            for j = 1, #kids do
                                local blk = kids[j]
                                local cn = CHILD[blk.Name]
                                if cn and blk:FindFirstChild(cn) then
                                    return blk, tostring(folder.Name)
                                end
                            end
                        end
                    end
                end
            end
            return nil
        end

        local function invokeDelete(rf, block)
            if rf:IsA("RemoteFunction") then
                rf:InvokeServer(block)
            else
                rf:FireServer(block)
            end
        end

        -- 两条通道各试一次，把真实结果告诉你
        -- 依次试三条路：队列 → 删除工具 → 本地清除，每步都给结论
        local function testSend()
            local target, owner = pickTarget()
            if not target then
                return "没有可测的目标（别人名下一个已充气的气球都没有）"
            end
            local label = owner .. "/" .. target.Name
            local ev = getQueueRemote()
            local rf = findDeleteRF()

            task.spawn(function()
                if ev then
                    pcall(function()
                        ev:FireServer({ { target } })
                    end)
                    task.wait(1)
                    if not target.Parent then
                        c.notify("测试：队列通道生效，服务器删掉了 " .. label, "success")
                        return
                    end
                    c.notify("测试：队列通道服务器没接受", "warning")
                else
                    c.notify("测试：环境里没有 QueueBlocksRequest，跳过", "info")
                end

                if rf then
                    pcall(invokeDelete, rf, target)
                    task.wait(1)
                    if not target.Parent then
                        c.notify("测试：删除工具生效，服务器删掉了 " .. label, "success")
                        return
                    end
                    c.notify("测试：删除工具也被服务器拒绝（说明服务器按归属校验）", "warning")
                else
                    c.notify("测试：背包里没有 DeleteTool，跳过", "info")
                end

                pcall(function()
                    target:Destroy()
                end)
                c.notify("测试：本地清除完成 " .. label .. "，只对你生效，服务器和别人那边还在", "info")
            end)

            return "开始测 " .. label .. "，结果会分条弹出"
        end


        mod.api = {
            start = start,
            stop = stop,
            scan = scan,
            refresh = scan,   -- 旧接口名，兼容外部检查
            test = testSend,
            sent = function()
                return st.sent or 0
            end,
            count = function()
                return #current
            end,
            hasRemote = function()
                return getQueueRemote() ~= nil
            end,
            mode = function()
                return st.mode
            end,
            setMode = function(m)
                if m ~= "local" and m ~= "delete" and m ~= "queue" then
                    return st.mode
                end
                st.mode = m
                refreshSent()
                return st.mode
            end,
        }
    end,

    enable = function(c, mod)
        if mod.state.on and mod.api then
            mod.api.start()
        end
    end,

    disable = function(c, mod)
        if mod.api then
            mod.api.stop()
        end
    end,

    build = function(section, ui, mod)
        local st = mod.state
        local refs = mod.__refs or {}
        mod.__refs = refs

        refs.sent = ui:Stat(section, "已提交清除（个）", "0")
        refs.state = ui:Label(section, "本次识别 0 个 · 清除方式：本地清除（只对你生效）")
        if mod.__refreshSent then
            mod.__refreshSent()
        end

        ui:Toggle(section, "开启反气球", st.on, function(on)
            if not mod.api then
                return
            end
            if on then
                if mod.api.start() then
                    Notify.push("已开启：气球充气的那一刻就会被清除", "success")
                else
                    Notify.push("没找到 workspace.Blocks，可能不在对局中", "warning")
                end
            else
                mod.api.stop()
                Notify.push("已关闭反气球", "info")
            end
        end)

        ui:Toggle(section, "白名单：同队玩家不动", st.whitelistTeam, function(on)
            st.whitelistTeam = on
            Store:set("noballoon.whitelistTeam", on)
        end)

        local foundRow = ui:List(section, 120)
        local function refreshFound()
            ui:ClearList(foundRow)
            if not mod.api then
                return
            end
            local items = mod.api.scan()
            if #items == 0 then
                ui:EmptyHint(foundRow, "没有识别到气球方块", "确认 workspace.Blocks 里有 BalloonBlock / ParachuteBlock")
                return
            end
            for i = 1, math.min(#items, 60) do
                ui:ListButton(foundRow, items[i].text, function() end, i)
            end
        end

        ui:Button(section, "诊断：看真实结构与识别结果", refreshFound)
        ui:Button(section, "测试 1 个（队列 → 删除工具 → 本地，逐步报结果）", function()
            if not mod.api or not mod.api.test then
                return
            end
            local msg = mod.api.test()
            Notify.push(msg, "info")
            refreshFound()
        end)

        ui:Button(section, "切换清除方式（本地 / 删除工具 / 队列）", function()
            if not mod.api then
                return
            end
            local order = { "local", "delete", "queue" }
            local cur = mod.api.mode()
            local nextMode = order[1]
            for i = 1, #order do
                if order[i] == cur then
                    nextMode = order[i % #order + 1]
                    break
                end
            end
            local got = mod.api.setMode(nextMode)
            local LABEL = {
                ["local"] = "本地清除（只对你生效）",
                delete = "删除工具（DeleteTool.RF）",
                queue = "队列（QueueBlocksRequest）",
            }
            Notify.push("清除方式已改为：" .. tostring(LABEL[got] or got), "info")
        end)

        ui:Button(section, "清零计数", function()
            st.sent = 0
            if mod.__refreshSent then
                mod.__refreshSent()
            end
        end)

        ui:Label(section, "识别同原版：只认 ParachuteBlock / BalloonBlock / BalloonStarBlock 三个名字，并且必须已经充气（挂着 Parachute 或 BalloonPart）才会动。")
        ui:Label(section, "范围只有 workspace.Blocks → 玩家文件夹 → 方块 两层；还没充气的会等它充气那一刻。")
        ui:Label(section, "服务器按归属校验，删别人名下的方块两条请求通道都被拒绝。默认“本地清除”：只在自己客户端销毁，自己看不到、不渲染、不掉帧；别人和服务器那边仍然存在。")
        ui:Label(section, "想要所有人那边也消失，需要方块归你所有，目前做不到。")
    end,
})

--===============================================================================================
-- 10.8 模块：载具强化（原 tools-modifiers 里的 spoofer）
-- 原理：喷气/推进器/船马达靠物理约束驱动，改约束里的速度/推力就能改变推力与速度。
--       Roblox 已弃用 BodyVelocity / BodyThrust，新地图多改用 LinearVelocity / VectorForce /
--       AlignPosition，所以这里按"约束类名 + 属性存在性"识别，而不是写死模型名与老类名。
--       车轮靠 MaxSpeed 这个 NumberValue 限速，单独按数值处理。
--===============================================================================================
Registry.register({
    id = "vehicle",
    alias = "载具",
    name = "载具强化",
    desc = "喷气、推进器、马达、车轮的倍率",

    state = {
        on = false,
        jets = 1,
        thrusters = 1,
        motors = 1,
        wheels = 1,
        parts = 0,
    },

    init = function(c, mod)
        local st = mod.state
        local tracks = {}
        local byObject = {}

        -- 模型名 → 分档：子串匹配、大小写不敏感，兼容各种改版命名
        local BUCKETS = {
            { key = "jets", hints = { "jet", "turbine" } },
            { key = "thrusters", hints = { "thrust" } },
            { key = "motors", hints = { "motor", "engine" } },
            { key = "wheels", hints = { "wheel", "tire", "tyre" } },
        }

        -- 物理约束：老式 Body* 与新版约束都要认（Roblox 已弃用 BodyVelocity/BodyThrust，
        -- 很多地图改用 LinearVelocity / VectorForce / AlignPosition，只认老类会全都匹配不到）
        local MOVER_ORDER = {
            "LinearVelocity", "VectorForce", "AlignPosition", "AlignOrientation",
            "BodyVelocity", "BodyThrust", "BodyAngularVelocity",
        }
        local MOVER_PROPS = {
            LinearVelocity = { "VectorVelocity", "Velocity", "MaxForce" },
            VectorForce = { "Force" },
            AlignPosition = { "MaxVelocity", "MaxForce" },
            AlignOrientation = { "MaxTorque" },
            BodyVelocity = { "Velocity" },
            BodyThrust = { "Force" },
            BodyAngularVelocity = { "AngularVelocity" },
        }

        -- 命名没有线索时按约束类型兜底归类
        local FALLBACK = {
            BodyThrust = "thrusters",
            VectorForce = "thrusters",
            BodyVelocity = "jets",
            LinearVelocity = "jets",
        }

        local function bucketOf(name)
            local low = string.lower(tostring(name))
            for i = 1, #BUCKETS do
                local b = BUCKETS[i]
                for j = 1, #b.hints do
                    if string.find(low, b.hints[j], 1, true) then
                        return b.key
                    end
                end
            end
            return nil
        end

        local function scaleOf(factor)
            local v = tonumber(st[factor])
            if not v or v <= 0 then
                return 1
            end
            return v
        end

        -- 同一个对象上可能有多个可缩放属性，按对象分桶记录，避免重复接管
        local function trackObj(object, prop, factor)
            local bag = byObject[object]
            if not bag then
                bag = {}
                byObject[object] = bag
            end
            if bag[prop] then
                return false
            end
            local ok, source = pcall(function()
                return object[prop]
            end)
            if not ok or source == nil then
                return false
            end
            local e = { object = object, prop = prop, factor = factor, source = source }
            bag[prop] = e
            tracks[#tracks + 1] = e
            -- 外部改了这个属性（服务器回写），把它当成新基准，避免倍率叠乘
            e.link = object:GetPropertyChangedSignal(prop):Connect(function()
                local now = object[prop]
                if now == e.mine then
                    return
                end
                e.source = now
            end)
            return true
        end

        local function pickProp(object, props)
            for i = 1, #props do
                local p = props[i]
                local ok, v = pcall(function()
                    return object[p]
                end)
                if ok and v ~= nil then
                    return p
                end
            end
            return nil
        end

        local function applyEntry(e)
            if not e.object or not e.object.Parent then
                return
            end
            local target = e.source * scaleOf(e.factor)
            e.mine = target
            local ok = pcall(function()
                if e.object[e.prop] ~= target then
                    e.object[e.prop] = target
                end
            end)
            if not ok then
                -- 有些属性只读，放弃这一条，避免每次刷新都抛错
                e.dead = true
            end
        end

        local counts = { jets = 0, thrusters = 0, motors = 0, wheels = 0 }
        local function recount()
            counts.jets, counts.thrusters, counts.motors, counts.wheels = 0, 0, 0, 0
            for i = 1, #tracks do
                local e = tracks[i]
                if not e.dead and counts[e.factor] then
                    counts[e.factor] = counts[e.factor] + 1
                end
            end
            st.parts = counts.jets + counts.thrusters + counts.motors + counts.wheels
            mod.__counts = counts
        end

        local function applyAll()
            for i = 1, #tracks do
                safe(applyEntry, tracks[i])
            end
            recount()
        end

        local diag = {}      -- 已识别的驱动
        local unknown = {}   -- 没找到驱动的模型名

        local function inspectModel(model)
            local bucket = bucketOf(model.Name)
            local found = 0
            local ok, list = pcall(function()
                return model:GetDescendants()
            end)
            if not ok or not list then
                return 0
            end
            for i = 1, #list do
                local d = list[i]
                local cls
                for k = 1, #MOVER_ORDER do
                    if d:IsA(MOVER_ORDER[k]) then
                        cls = MOVER_ORDER[k]
                        break
                    end
                end
                if cls then
                    local factor = bucket or FALLBACK[cls]
                    if factor then
                        local prop = pickProp(d, MOVER_PROPS[cls])
                        if prop then
                            -- 已经接管过的也算命中，否则重扫一次就会全部误报"未找到"
                            local bag = byObject[d]
                            local known = bag and bag[prop]
                            if known or trackObj(d, prop, factor) then
                                found = found + 1
                                diag[#diag + 1] = string.format("%s · %s.%s ×%.1f",
                                    model.Name, cls, prop, scaleOf(factor))
                            end
                        end
                    end
                elseif d:IsA("NumberValue") and (d.Name == "MaxSpeed" or d.Name == "Speed") then
                    local bag = byObject[d]
                    local known = bag and bag["Value"]
                    if known or trackObj(d, "Value", "wheels") then
                        found = found + 1
                        diag[#diag + 1] = string.format("%s · NumberValue.%s ×%.1f",
                            model.Name, d.Name, scaleOf("wheels"))
                    end
                end
            end
            if found == 0 then
                unknown[#unknown + 1] = model.Name
            end
            return found
        end

        local function scan()
            diag = {}
            unknown = {}
            local root
            safe(function()
                root = workspace:FindFirstChild("Blocks")
            end)
            root = root or workspace

            local n = 0
            local visited = {}
            local function walk(container, depth)
                if not container or depth > 3 or visited[container] then
                    return
                end
                visited[container] = true
                local ok, kids = pcall(function()
                    return container:GetChildren()
                end)
                if not ok or not kids then
                    return
                end
                for i = 1, #kids do
                    local ch = kids[i]
                    if ch:IsA("Model") then
                        n = n + inspectModel(ch)
                        -- 名字没线索的模型继续往里找子模型（整艘船常被包成一个 Model）
                        if not bucketOf(ch.Name) then
                            walk(ch, depth + 1)
                        end
                    elseif ch:IsA("Folder") then
                        walk(ch, depth + 1)
                    end
                end
            end
            walk(root, 0)
            return n
        end

        local function stop()
            for i = 1, #tracks do
                local e = tracks[i]
                if e.link then
                    pcall(function()
                        e.link:Disconnect()
                    end)
                end
                if e.object and e.object.Parent then
                    pcall(function()
                        e.object[e.prop] = e.source
                    end)
                end
            end
            tracks = {}
            byObject = {}
            st.parts = 0
        end

        -- 注意：原来用"帧数取模"节流，帧率越高跑得越勤（196 帧时扫描频率是设计值的 3 倍多）。
        -- 改成按真实时间累计，与帧率无关。
        local accApply, accScan = 0, 0
        on(RunService.Heartbeat, function(dt)
            if not st.on or not mod.enabled then
                return
            end
            dt = tonumber(dt) or 0
            accApply = accApply + dt
            accScan = accScan + dt
            if accApply >= 0.5 then
                accApply = 0
                applyAll()
            end
            if accScan >= 5 then
                accScan = 0
                scan()
            end
        end)

        mod.api = {
            start = function()
                st.on = true
                scan()
                applyAll()
                return st.parts
            end,
            stop = function()
                st.on = false
                stop()
            end,
            rescan = function()
                scan()
                applyAll()
                return st.parts
            end,
            count = function()
                return st.parts
            end,
            counts = function()
                return counts
            end,
            -- 诊断：列出识别到的驱动，以及完全没找到驱动的模型名
            diagnose = function()
                scan()
                recount()
                local out = {}
                for i = 1, #diag do
                    out[#out + 1] = { text = diag[i], ok = true }
                end
                for i = 1, math.min(#unknown, 20) do
                    out[#out + 1] = { text = unknown[i] .. " · 未找到驱动", ok = false }
                end
                return out, #diag, #unknown
            end,
        }
    end,

    enable = function(c, mod)
        if mod.state.on and mod.api then
            mod.api.start()
        end
    end,

    disable = function(c, mod)
        if mod.api then
            mod.api.stop()
        end
    end,

    build = function(section, ui, mod)
        local st = mod.state
        local refs = mod.__refs or {}
        mod.__refs = refs

        refs.counts = ui:Label(section, "已识别：喷气 0 · 推进器 0 · 马达 0 · 车轮 0")

        local function refreshCounts()
            local c = mod.api and mod.api.counts and mod.api.counts() or {}
            if refs.counts then
                refs.counts.Text = string.format("已识别：喷气 %d · 推进器 %d · 马达 %d · 车轮 %d",
                    c.jets or 0, c.thrusters or 0, c.motors or 0, c.wheels or 0)
            end
        end
        mod.__refreshCounts = refreshCounts

        ui:Toggle(section, "开启载具强化", st.on, function(on)
            st.on = on
            Store:set("vehicle.on", on)
            if not mod.api then
                return
            end
            if on then
                local n = mod.api.start()
                if mod.__refreshCounts then
                    mod.__refreshCounts()
                end
                if n == 0 then
                    Notify.push("没找到喷气/推进器/马达，点「列出识别结果」看具体原因", "warning")
                else
                    Notify.push("已接管 " .. tostring(n) .. " 个载具部件", "success")
                end
            else
                mod.api.stop()
                Notify.push("已还原载具参数", "info")
            end
        end)

        local function setter(key, label)
            ui:Slider(section, label, 0.5, 10, 0.5, st[key], function(v)
                st[key] = v
                Store:set("vehicle." .. key, v)
                if mod.api then
                    mod.api.rescan()
                end
            end)
        end
        setter("jets", "喷气倍率")
        setter("thrusters", "推进器倍率")
        setter("motors", "船马达倍率")
        setter("wheels", "车轮速度倍率")

        local diagList = ui:List(section, 120)

        local function refreshDiag()
            ui:ClearList(diagList)
            if not mod.api then
                return
            end
            local items, okN, badN = mod.api.diagnose()
            refreshCounts()
            if #items == 0 then
                ui:EmptyHint(diagList, "没有找到任何载具方块", "先在方块里放喷气、推进器或马达")
                return
            end
            for i = 1, #items do
                ui:ListButton(diagList, items[i].text, function() end, i)
            end
        end

        ui:Button(section, "重新扫描载具", function()
            if mod.api then
                local n = mod.api.rescan()
                refreshCounts()
                Notify.push("已接管 " .. tostring(n) .. " 个部件", "info")
            end
        end)

        ui:Button(section, "列出识别结果（排查用）", refreshDiag)

        ui:Label(section, "只改客户端物理参数，飞机会变快但不会改服务器数据；倍率过高容易被判定异常。")
    end,
})

--===============================================================================================
-- 10.9 模块：涂装与拆除（原 free-troll）
-- 依赖背包里的 Delete Tool / Painting Tool：脚本拿到工具内的 RF 远程函数后批量调用，
-- 颜色由工具自身的选色面板决定，脚本不伪造颜色。
--===============================================================================================
Registry.register({
    id = "troll",
    alias = "涂装",
    name = "涂装与拆除",
    desc = "批量删除、批量上色、循环删除",

    state = {
        loopDelete = false,
        done = 0,
        rate = 30,              -- 删除：每秒请求数
        paintHex = "",          -- 空表示用工具自身选中的颜色
        paintLoop = false,      -- 循环彩虹上色
        paintInterval = 1.5,    -- 每轮间隔（秒）
        paintRate = 200,        -- 上色：每秒方块数（参考脚本 rate 默认 200）
        includeOthers = false,  -- 默认只染自己的方块
        lastSent = 0,
        lastChanged = nil,
        lastSample = 0,
    },

    init = function(c, mod)
        local st = mod.state
        local refs = mod.__refs or {}
        mod.__refs = refs
        local busy = false
        local loopThread

        -- 旧存档里没有这些字段，先把默认值补齐（滑块拿到 nil 会显示成 0）
        st.paintRate = tonumber(st.paintRate) or 200
        st.includeOthers = st.includeOthers and true or false
        st.rate = tonumber(st.rate) or 30

        local function refreshCount()
            if refs.done then
                refs.done.Text = tostring(st.done or 0)
            end
        end

        local function norm(s)
            return (string.lower(tostring(s)):gsub("[%s%-_]", ""))
        end

        -- 按关键字在背包和角色身上找工具
        local function findTool(keyword)
            local key = norm(keyword)
            local containers = {}
            safe(function()
                local bp = LocalPlayer:FindFirstChild("Backpack")
                if bp then
                    containers[#containers + 1] = bp
                end
                if LocalPlayer.Character then
                    containers[#containers + 1] = LocalPlayer.Character
                end
            end)
            for i = 1, #containers do
                local ok, tools = pcall(function()
                    return containers[i]:GetChildren()
                end)
                if ok and tools then
                    for j = 1, #tools do
                        local t = tools[j]
                        if t:IsA("Tool") and string.find(norm(t.Name), key, 1, true) then
                            return t
                        end
                    end
                end
            end
            return nil
        end

        local function getRF(tool)
            if not tool then
                return nil
            end
            local rf
            safe(function()
                rf = tool:FindFirstChild("RF")
            end)
            if rf and (rf:IsA("RemoteFunction") or rf:IsA("RemoteEvent")) then
                return rf
            end
            return nil
        end

        -- 参考脚本 D("PaintingTool") 的做法：
        --   ① 先在角色身上找（已装备）——直接用，不改动；
        --   ② 找不到就从背包挪到角色身上（= 装备），同时停掉工具内的 LocalScript，
        --      用完再放回背包并恢复脚本。
        -- 这一步不能省：服务器只认"装备状态"发来的上色/删除请求，工具留在背包里时
        -- 请求会被静默丢弃 —— 表现就是"第一次能用，之后怎么点都不染色"。
        local function borrowTool(keyword)
            local tool = findTool(keyword)
            if not tool then
                return nil, nil, nil
            end

            local char, bp
            safe(function()
                char = LocalPlayer.Character
                bp = LocalPlayer:FindFirstChildOfClass("Backpack")
                    or LocalPlayer:FindFirstChild("Backpack")
            end)

            local alreadyEquipped = (char ~= nil and tool.Parent == char)
            local disabled = {}
            local moved = false

            if not alreadyEquipped and char then
                pcall(function()
                    local desc = tool:GetDescendants()
                    for i = 1, #desc do
                        local d = desc[i]
                        if d:IsA("LocalScript") and not d.Disabled then
                            d.Disabled = true
                            disabled[#disabled + 1] = d
                        end
                    end
                    tool.Parent = char
                    moved = true
                end)
            end

            -- 装备要等属性复制到服务器后才被认可，否则请求仍会被当成"未装备"
            if moved then
                task.wait(0.12)
            end

            local rf = getRF(tool)
            local restored = false
            local function restore()
                if restored then
                    return
                end
                restored = true
                if not moved then
                    return
                end
                pcall(function()
                    if tool.Parent == char and bp then
                        tool.Parent = bp
                    end
                end)
                for i = 1, #disabled do
                    if disabled[i].Parent then
                        pcall(function()
                            disabled[i].Disabled = false
                        end)
                    end
                end
            end

            return tool, rf, restore
        end

        -- 收集方块。scope = "mine" 只取自己文件夹下的（默认），"all" 取全图。
        -- 只染自己的：数量小、立即能看到结果，也不会动别人的建筑。
        local function collectBlocks(scope)
            local out = {}
            local blocks
            safe(function()
                blocks = workspace:FindFirstChild("Blocks")
            end)
            if not blocks then
                return out
            end
            local ok, folders = pcall(function()
                return blocks:GetChildren()
            end)
            if not ok or not folders then
                return out
            end
            local mine = tostring(LocalPlayer.Name)
            local wantAll = (scope == "all")

            for i = 1, #folders do
                local child = folders[i]
                -- 两种布局都兼容：Blocks/<方块> 或 Blocks/<玩家>/<方块>
                if child:IsA("Model") then
                    -- 扁平布局没有归属信息，只能全部收下
                    out[#out + 1] = child
                else
                    local owned = (tostring(child.Name) == mine)
                    if wantAll or owned then
                        local ok2, models = pcall(function()
                            return child:GetChildren()
                        end)
                        if ok2 and models then
                            for j = 1, #models do
                                if models[j]:IsA("Model") then
                                    out[#out + 1] = models[j]
                                end
                            end
                        end
                    end
                end
            end
            return out
        end

        -- 单独删除：逐个调用，带节流，避免请求风暴
        local function deleteAll()
            if busy then
                return false, "正在执行上一次操作"
            end
            -- 删除沿用原脚本行为：全图（含别人的）
            local list = collectBlocks("all")
            if #list == 0 then
                return false, "工作区里没有可删除的方块"
            end
            local tool, rf, restore = borrowTool("Delete")
            if not tool then
                return false, "背包里没有删除工具（Delete Tool）"
            end
            if not rf then
                restore()
                return false, "删除工具里没有 RF 远程对象"
            end
            busy = true
            local per = math.max(1, tonumber(st.rate) or 30)
            task.spawn(function()
                local sent = 0
                for i = 1, #list do
                    if not mod.enabled then
                        break
                    end
                    local block = list[i]
                    if block.Parent then
                        local ok = pcall(function()
                            rf:InvokeServer(block)
                        end)
                        if ok then
                            sent = sent + 1
                        end
                    end
                    task.wait(1 / per)
                end
                st.done = (st.done or 0) + sent
                refreshCount()
                if restore then
                    restore()
                end
                busy = false
            end)
            return true, "已开始删除 " .. tostring(#list) .. " 个方块"
        end

        -- 颜色解析：6 位 HEX → Color3
        local function hexToColor(hex)
            hex = tostring(hex or ""):gsub("[^%x]", "")
            if #hex ~= 6 then
                return nil
            end
            local r = tonumber(string.sub(hex, 1, 2), 16)
            local g = tonumber(string.sub(hex, 3, 4), 16)
            local b = tonumber(string.sub(hex, 5, 6), 16)
            if not r or not g or not b then
                return nil
            end
            return Color3.fromRGB(r, g, b)
        end

        -- 服务器要的是「{方块, 颜色}」成对条目，不是裸方块数组；
        -- 一次几十条，避免单次请求过大被丢弃。
        -- 每批 20 条：参考脚本用固定批大小配合 rate=200/s 的节流；
        -- 批太大更容易被服务器判为异常请求而整批丢弃。
        local BATCH = 20

        -- 面板状态行：范围 / 目标数 / 上次提交 / 抽样确认
        local function refreshStatus()
            if not refs.status then
                return
            end
            local scope = st.includeOthers and "全部玩家" or "仅自己"
            local n = #collectBlocks(st.includeOthers and "all" or "mine")
            local parts = { string.format("范围：%s · 目标 %d 个", scope, n) }
            if (tonumber(st.lastSent) or 0) > 0 then
                parts[#parts + 1] = string.format("上次提交 %d", st.lastSent)
            end
            if st.lastChanged ~= nil then
                parts[#parts + 1] = string.format("确认变色 %d/%d",
                    tonumber(st.lastChanged) or 0, tonumber(st.lastSample) or 0)
            end
            refs.status.Text = table.concat(parts, " · ")
        end

        -- 非阻塞派发。
        -- 原实现是在调用线程里同步 InvokeServer：每批都要等一次服务器往返，
        -- 方块一多，点一下就要愣好几秒才有反应。现在改成独立线程顺序派发，
        -- 批与批之间只按「每秒方块数」让出，点击立即返回。
        local function dispatch(rf, payload, done)
            local total = #payload
            local per = math.max(1, tonumber(st.paintRate) or 200)
            task.spawn(function()
                local sent = 0
                for i = 1, total, BATCH do
                    if not mod.enabled then
                        break
                    end
                    local chunk = {}
                    for j = i, math.min(i + BATCH - 1, total) do
                        chunk[#chunk + 1] = payload[j]
                    end
                    local ok = pcall(function()
                        rf:InvokeServer(chunk)
                    end)
                    if ok then
                        sent = sent + #chunk
                    end
                    task.wait(math.max(0.02, #chunk / per))
                end
                if done then
                    pcall(done, sent)
                end
            end)
            return total
        end

        -- 方块通常是 Model，颜色在它内部的部件上（PPart），
        -- 直接读 Model.Color 永远是 nil，抽样就永远判成"没变色"。
        local function colorPartOf(block)
            if not block then
                return nil
            end
            local isPart = false
            pcall(function()
                isPart = block:IsA("BasePart")
            end)
            if isPart then
                return block
            end
            local found
            pcall(function()
                local direct = block:FindFirstChild("PPart")
                if direct and direct:IsA("BasePart") then
                    found = direct
                end
                if not found then
                    local desc = block:GetDescendants()
                    for i = 1, #desc do
                        if desc[i]:IsA("BasePart") then
                            found = desc[i]
                            break
                        end
                    end
                end
            end)
            return found
        end

        -- 抽样记录颜色，用于判断「请求发出去后有没有真的生效」
        local function sampleColors(list, want)
            local picks = {}
            local total = #list
            if total == 0 or want <= 0 then
                return picks
            end
            local step = math.max(1, math.floor(total / want))
            for i = 1, total, step do
                local part = colorPartOf(list[i])
                if part and part.Parent then
                    local c
                    pcall(function()
                        c = part.Color
                    end)
                    if c then
                        picks[#picks + 1] = { part = part, color = c }
                    end
                end
                if #picks >= want then
                    break
                end
            end
            return picks
        end

        local function changedCount(samples)
            local n = 0
            for i = 1, #samples do
                local sm = samples[i]
                if sm.part and sm.part.Parent then
                    local c
                    pcall(function()
                        c = sm.part.Color
                    end)
                    if c and (c.R ~= sm.color.R or c.G ~= sm.color.G or c.B ~= sm.color.B) then
                        n = n + 1
                    end
                end
            end
            return n
        end

        local function buildPayload(list, pick)
            local payload = {}
            for i = 1, #list do
                local color = pick and pick(i) or nil
                if color then
                    payload[#payload + 1] = { list[i], color }
                else
                    -- 不指定颜色时交给工具自身的选色，条目仍然保持成对结构
                    payload[#payload + 1] = { list[i] }
                end
            end
            return payload
        end

        local function paintWith(hex, rainbow, label)
            if busy then
                return false, "正在执行上一次操作"
            end
            local list = collectBlocks(st.includeOthers and "all" or "mine")
            if #list == 0 then
                return false, st.includeOthers
                    and "workspace.Blocks 里没有方块"
                    or "没有找到自己的方块（勾选「包含其他玩家」可处理全图）"
            end

            local tool, rf, restore = borrowTool("Paint")
            if not tool then
                return false, "背包里没有上色工具（Painting Tool）"
            end
            if not rf then
                restore()
                return false, "上色工具里没有 RF 远程对象"
            end

            local base = hexToColor(hex)
            local pick
            if rainbow then
                pick = function()
                    return Color3.fromHSV(math.random(), 0.85, 1)
                end
            elseif base then
                pick = function()
                    return base
                end
            end

            local payload = buildPayload(list, pick)
            local samples = (not rainbow) and sampleColors(list, 6) or {}
            busy = true
            local expected = dispatch(rf, payload, function(sent)
                -- 收尾一律走 pcall + restore，任何异常都不能让 busy 卡死或工具留在身上
                local ok, err = pcall(function()
                    st.done = (st.done or 0) + sent
                    st.lastSent = sent
                    st.lastChanged = nil
                    st.lastSample = #samples
                    refreshCount()
                    refreshStatus()

                    -- 等服务器把颜色复制回来，再抽样确认是否真的变色
                    if #samples > 0 then
                        task.wait(0.9)
                        local changed = changedCount(samples)
                        st.lastChanged = changed
                        refreshStatus()
                        if changed == 0 and sent > 0 then
                            safe(function()
                                c.notify("上色请求已发出，但没有方块变色：可能被服务器限流。把「每秒方块数」调低再试", "warning")
                            end)
                        end
                    end
                end)
                if not ok then
                    Log.error("上色收尾出错：" .. tostring(err))
                end
                restore()
                busy = false
            end)

            local tail = base and ("，颜色 #" .. tostring(hex):upper())
                or (rainbow and "，彩虹随机色" or "，用工具当前颜色")
            return true, string.format("已提交 %d 个方块%s（后台发送，约 %d 个/秒）",
                expected, tail, math.floor(tonumber(st.paintRate) or 200))
        end

        local function paintAll()
            return paintWith(st.paintHex, false, "上色")
        end

        -- 循环彩虹：每轮把整体色相往前推一点，同一轮里方块按顺序错开色相，
        -- 于是看起来是一道沿着船流动的渐变，而不是满船乱闪的随机色。
        local hue = 0
        -- 单轮流动上色。rf 由调用方提供，restore 在该轮派发结束后回调，
        -- 这样循环模式可以只借用一次工具，不必每轮装备/卸下一遍。
        local function cycleOnce(rf, restore)
            if busy then
                if restore then
                    restore()
                end
                return false, "正在执行上一次操作"
            end
            local list = collectBlocks(st.includeOthers and "all" or "mine")
            if #list == 0 then
                if restore then
                    restore()
                end
                return false, "没有找到可上色的方块"
            end

            local total = math.max(1, #list)
            local phase = hue
            local pick = function(i)
                local offset = (i - 1) / total * 0.6
                return Color3.fromHSV((phase + offset) % 1, 0.85, 1)
            end
            local payload = buildPayload(list, pick)

            busy = true
            local expected = dispatch(rf, payload, function(sent)
                local ok, err = pcall(function()
                    hue = (hue + 0.06) % 1
                    st.done = (st.done or 0) + sent
                    st.lastSent = sent
                    st.lastChanged = nil
                    st.lastSample = 0
                    refreshCount()
                    refreshStatus()
                end)
                if not ok then
                    Log.error("循环上色收尾出错：" .. tostring(err))
                end
                if restore then
                    restore()
                end
                busy = false
            end)
            return true, expected
        end

        local function paintCycle()
            if busy then
                return false, "正在执行上一次操作"
            end
            if #collectBlocks(st.includeOthers and "all" or "mine") == 0 then
                return false, "没有找到可上色的方块"
            end
            local tool, rf, restore = borrowTool("Paint")
            if not tool then
                return false, "背包里没有上色工具（Painting Tool）"
            end
            if not rf then
                restore()
                return false, "上色工具里没有 RF 远程对象"
            end
            return cycleOnce(rf, restore)
        end

        local paintThread
        local function stopPaintLoop()
            st.paintLoop = false
            paintThread = nil
        end

        local function startPaintLoop()
            stopPaintLoop()
            st.paintLoop = true
            -- 循环期间只借用一次工具：否则每轮都会装备/卸下，手里的物品会反复闪。
            paintThread = task.spawn(function()
                local tool, rf, restore = borrowTool("Paint")
                if not tool or not rf then
                    if restore then
                        restore()
                    end
                    st.paintLoop = false
                    safe(function()
                        c.notify("背包里没有上色工具，循环彩虹未启动", "warning")
                    end)
                    return
                end
                while st.paintLoop and mod.enabled and isAlive() do
                    if not busy then
                        cycleOnce(rf, nil)
                    end
                    task.wait(math.max(0.5, tonumber(st.paintInterval) or 1.5))
                end
                if restore then
                    restore()
                end
            end)
            return true
        end

        local function stopLoop()
            st.loopDelete = false
            loopThread = nil
        end

        local function startLoop()
            stopLoop()
            st.loopDelete = true
            -- 用状态位控制退出，卸载时 isAlive() 变 false 就会自然结束
            loopThread = task.spawn(function()
                while st.loopDelete and mod.enabled and isAlive() do
                    deleteAll()
                    task.wait(1)
                end
            end)
            return true
        end

        mod.api = {
            deleteAll = deleteAll,
            paintAll = paintAll,
            paintRainbow = function()
                return paintWith(nil, true, "彩虹")
            end,
            paintCycle = paintCycle,
            paintLoopStart = startPaintLoop,
            paintLoopStop = stopPaintLoop,
            setPaintHex = function(hex)
                st.paintHex = tostring(hex or "")
                return hexToColor(st.paintHex) ~= nil
            end,
            startLoop = startLoop,
            stopLoop = stopLoop,
            findTool = findTool,
            count = function(scope)
                return #collectBlocks(scope or (st.includeOthers and "all" or "mine"))
            end,
            setScope = function(includeOthers)
                st.includeOthers = includeOthers and true or false
                refreshStatus()
            end,
            refreshStatus = refreshStatus,
            -- 供测试与排查使用
            __borrow = borrowTool,
            __dispatch = dispatch,
            __isBusy = function()
                return busy
            end,
        }
    end,

    enable = function() end,

    disable = function(c, mod)
        if mod.api then
            mod.api.stopLoop()
            mod.api.paintLoopStop()
        end
    end,

    build = function(section, ui, mod)
        local st = mod.state
        local refs = mod.__refs or {}
        mod.__refs = refs

        refs.done = ui:Stat(section, "已提交次数", tostring(st.done or 0))
        refs.status = ui:Label(section, "范围：仅自己 · 目标 0 个")
        if mod.api and mod.api.refreshStatus then
            safe(mod.api.refreshStatus)
        end

        ui:Toggle(section, "包含其他玩家的方块（默认只染自己的）", st.includeOthers, function(on)
            st.includeOthers = on
            if mod.api then
                safe(mod.api.setScope, on)
            end
            Notify.push(on and "范围：全部玩家的方块" or "范围：只处理自己的方块", "info")
        end)

        ui:Button(section, "删除全部方块", function()
            if not mod.api then
                return
            end
            local ok, msg = mod.api.deleteAll()
            Notify.push(msg, ok and "success" or "warning")
        end)

        ui:Input(section, "上色颜色（6 位 HEX，留空 = 用工具当前色）", "例如 FF3B30", st.paintHex or "", function(text)
            local hex = string.upper((tostring(text):gsub("[^%x]", "")))
            if hex == "" then
                st.paintHex = ""
                Store:set("troll.paintHex", "")
                Notify.push("已改用上色工具当前的选色", "info")
                return
            end
            if #hex ~= 6 then
                Notify.push("HEX 需要 6 位，例如 FF3B30", "warning")
                return
            end
            st.paintHex = hex
            Store:set("troll.paintHex", hex)
            Notify.push("上色颜色已设为 #" .. hex, "success")
        end)

        local PRESETS = {
            { "红色", "FF3B30" },
            { "蓝色", "3B82E0" },
            { "绿色", "34C759" },
            { "金色", "E0A93B" },
            { "白色", "FFFFFF" },
        }
        for i = 1, #PRESETS do
            local preset = PRESETS[i]
            ui:Button(section, "预设：" .. preset[1] .. "（#" .. preset[2] .. "）", function()
                st.paintHex = preset[2]
                Store:set("troll.paintHex", preset[2])
                if mod.api then
                    local ok, msg = mod.api.paintAll()
                    Notify.push(msg, ok and "success" or "warning")
                end
            end)
        end

        ui:Button(section, "按当前颜色上色全部方块", function()
            if not mod.api then
                return
            end
            local ok, msg = mod.api.paintAll()
            Notify.push(msg, ok and "success" or "warning")
        end)

        ui:Button(section, "彩虹上色（每个方块随机色）", function()
            if not mod.api then
                return
            end
            local ok, msg = mod.api.paintRainbow()
            Notify.push(msg, ok and "success" or "warning")
        end)

        ui:Toggle(section, "循环彩虹上色（持续流动变色）", st.paintLoop, function(on)
            if not mod.api then
                return
            end
            if on then
                local tool = mod.api.findTool("Paint")
                if not tool then
                    Notify.push("背包里没有上色工具，循环上色未启动", "warning")
                    return
                end
                mod.api.paintLoopStart()
                Notify.push("已开启循环彩虹上色，每 " .. tostring(st.paintInterval) .. " 秒一轮", "success")
            else
                mod.api.paintLoopStop()
                Notify.push("已停止循环彩虹上色", "info")
            end
        end)

        ui:Slider(section, "循环间隔（秒）", 0.5, 10, 0.5, st.paintInterval, function(v)
            st.paintInterval = v
            Store:set("troll.paintInterval", v)
        end)

        ui:Slider(section, "每秒方块数（上色速率）", 30, 400, 10, st.paintRate, function(v)
            st.paintRate = v
            Store:set("troll.paintRate", v)
        end)

        ui:Button(section, "单轮流动上色（不循环）", function()
            if not mod.api then
                return
            end
            local ok, sent = mod.api.paintCycle()
            if ok then
                Notify.push("本轮已提交 " .. tostring(sent) .. " 个方块上色", "success")
            else
                Notify.push(tostring(sent), "warning")
            end
        end)

        ui:Toggle(section, "循环删除（每秒一次）", st.loopDelete, function(on)
            if not mod.api then
                return
            end
            if on then
                local tool = mod.api.findTool("Delete")
                if not tool then
                    Notify.push("背包里没有删除工具，循环删除未启动", "warning")
                    return
                end
                mod.api.startLoop()
                Notify.push("已开启循环删除", "warning")
            else
                mod.api.stopLoop()
                Notify.push("已停止循环删除", "info")
            end
        end)

        ui:Slider(section, "每秒请求数", 5, 60, 5, st.rate, function(v)
            st.rate = v
            Store:set("troll.rate", v)
        end)

        ui:Button(section, "清零计数", function()
            st.done = 0
            if refs.done then
                refs.done.Text = "0"
            end
        end)

        ui:Label(section, "需要背包里有删除工具 / 上色工具。脚本会临时把工具装备到角色身上再发请求（服务器只认装备状态的请求），用完自动放回背包。")
        ui:Label(section, "上色按「{方块, 颜色}」成对提交，每批 20 个，默认约 200 个/秒；留空颜色则用工具当前选中的颜色。")
        ui:Label(section, "「确认变色」是抽样 6 个方块、0.9 秒后看颜色有没有真的变；如果一直是 0，说明请求被限流，把「每秒方块数」调低再试。")
        ui:Label(section, "这是对抗性操作，会影响同服其他玩家的建筑，后果自负。")
    end,
})

--===============================================================================================
-- 10.9b 卷尺 Pro 主体（整合 TinyRuler v3.4，原样封装，不修改其内部实现）
-- 说明：该工具自带重入保护（_G.__TinyRulerCleanup），重复注入会先清理上一个实例。
--===============================================================================================
local function TinyRulerMain()
-- ============================================================
-- TinyRuler · BABFT 卷尺 Pro — v3.4 「AURORA · ADAPTIVE」
-- 把游戏自带的 ScalingTool 改造成「下限 0.005」的版本
--
-- 本版只重写「界面层」，所有提交/锁定/手柄/移动端流程保持原样：
--   · 保留物品栏里的原版卷尺（外观、RF 都不动），只禁用它的客户端脚本；
--   · 触摸 / 点击方块 → 选中并高亮（SelectionBox）；
--   · 手机端和原版一样：选中后弹出 TabletToolGui 面板，点 Place 才生成手柄并锁相机；
--   · 电脑端：点方块直接出现青色 Resize 手柄；
--   · 拖动手柄实时改尺寸；松手走 ScalingTool.RF:InvokeServer(model, size, cframe) 提交，
--     服务端返回 nil 但会真的应用尺寸，所以用「回读尺寸」判断成功/回滚；
--   · 左侧 Dock 显示方块图片、库存、本次消耗、三轴尺寸与步长（自由 / 0.005 / 0.01 / 0.05 / 0.1 / 自定）。
--
-- v3.2 界面（AURORA · LEFT DOCK）：
--   · Dock 停靠屏幕左侧：电脑贴左垂直居中，手机贴左靠上（面板几乎满宽，居中会挡住建造区）；
--     胶囊 ⇄ 仪表盘，只向右侧展开；手机端首次选中方块自动展开；
--   · 三轴尺寸条（X 赤 / Y 青 / Z 蓝），拖动哪根轴哪根亮起；
--   · 数值滚动缓动、图标 3D 转台、顶部呼吸光缝、成功扫光、拒绝抖动；
--   · 步长分段控件带滑动指针，自定输入按需展开（手机端不占常驻空间）；
--   · 手机端大号 CTA「开始缩放」，选中即亮，按压回弹；
--   · 折叠箭头是左右方向（› / ‹），与左侧停靠一致。
--
-- v3.3（手机端可用性 + 瘦身）：
--   · 修掉手机端「点不到方块」：旧版 guiAt 用 GetGuiObjectsAtPosition 判「点在 GUI 上」，
--     而全屏透明 Dock 本身也是 GUI 对象，任何位置都会命中 → 所有触摸都被吞掉；
--     现在只认 Root（面板本体）内部的对象，面板以外一律放行；
--   • 手机端整体收窄：展开 384→310，胶囊 330×46→268×42，同屏遮挡约少 1/4；
--   · 手机端统计行并进标题行，「自定」行高再收紧，展开面板高度 227→190。
--
-- v3.4（视口自适应 / 三档布局）：
--   · 缩放从「只看视口短边」改成「可用宽 + 可用高」双约束：宽度决定面板占屏比例（目标约 1/3），
--     高度决定面板高度上限（约 47% 可用高），两处同时算，取更小的那个；
--   · 顶部 GuiInset 计入可用高度（Roblox 顶栏会吃掉 36~48 逻辑像素，旧版完全没扣）；
--   · 三档布局：紧凑（可用宽 <720：面板 290 / 胶囊 250 / 5 个步长 / 图标 34）、
--     标准（310 / 268 / 6 档 / 36）、宽屏（>=1100：342 / 296 / 6 档 / 40）；
--   · 缩放夹在 0.80~1.04（宽屏 1.08），竖屏另走 `宽/560` 兜底；
--   · 胶囊内部按胶囊宽度摊开（标题 / 版本徽标 / 尺寸文本不再写死像素）。
--
-- 用法：
--   执行器加载本脚本 → 打开背包，装备「ScalingTool」（卷尺）→ 点方块。
--   电脑：选中后直接拖青色手柄；
--   手机：点方块选中 → 点 Dock 上「开始缩放」（或原版面板 Place）→ 拖青色手柄。
--
-- 注意：
--   · 服务端规则仍然生效：只能缩自己名下的方块、建造区内、库存足够、普通方块；
--     未生效时尺寸会自动回滚，顶部会短暂提示。
--   · 本脚本会禁用原版卷尺的客户端脚本，直到你重新进游戏才恢复。
-- ============================================================

local Players = game:GetService("Players")
local UIS = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local RS = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local GuiService = game:GetService("GuiService")
local LP = Players.LocalPlayer
local mouse = LP:GetMouse()

local VERSION = "3.4"
local MIN_SIZE = 0.005
local HANDLE_COLOR = Color3.fromRGB(60, 180, 230)
local SELECT_COLOR = Color3.fromRGB(60, 180, 230)
local SELECT_SURFACE = Color3.fromRGB(172, 172, 0)
local CAM_BIND = "TinyRulerCamLock" -- 保留给锁相机用，默认不启用

-- ------------------------- 视觉令牌 -------------------------

local PAL = {
    void    = Color3.fromRGB(9, 11, 15),
    panel   = Color3.fromRGB(14, 17, 22),
    text    = Color3.fromRGB(234, 239, 246),
    sub     = Color3.fromRGB(146, 157, 175),
    faint   = Color3.fromRGB(108, 120, 136),
    line    = Color3.fromRGB(255, 255, 255),
    accent  = Color3.fromRGB(62, 190, 235),
    accent2 = Color3.fromRGB(118, 236, 208),
    ok      = Color3.fromRGB(122, 224, 176),
    warn    = Color3.fromRGB(242, 170, 96),
    danger  = Color3.fromRGB(244, 112, 112),
    ax      = Color3.fromRGB(234, 138, 116),
    ay      = Color3.fromRGB(146, 214, 170),
    az      = Color3.fromRGB(118, 186, 234),
}

local EASE_SOFT = TweenInfo.new(0.18, Enum.EasingStyle.Sine, Enum.EasingDirection.Out)
local EASE_SNAP = TweenInfo.new(0.22, Enum.EasingStyle.Quart, Enum.EasingDirection.Out)
local EASE_OUT  = TweenInfo.new(0.34, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
local EASE_BACK = TweenInfo.new(0.38, Enum.EasingStyle.Back, Enum.EasingDirection.Out)

local AXIS_ORDER = { "x", "y", "z" }

local State = {
    tool = nil,
    rf = nil,
    equipped = false,
    gui = nil,
    selection = nil,
    handles = nil,
    hovered = nil,
    step = 0,
    dragStart = nil,   -- { size = Vector3, cf = CFrame }
    camLocked = false,
    toastToken = 0,
    bound = false,
    touchMode = false,     -- 是否用触摸操作过（移动端）
    iconFrame = nil,       -- ViewportFrame（方块图片）
    iconModel = nil,       -- 当前图标对应的方块 Model
    customBox = nil,       -- 自定义步长输入框
    selPart = nil,         -- 当前选中的 PrimaryPart（手机端选中后记录，点「开始缩放」才建手柄）

    -- v2 界面状态
    expanded = false,
    userCollapsed = false,
    autoExpanded = false,
    customOpen = false,
    clock = 0,
    viz = { x = 0, y = 0, z = 0 },
    axisValueLabels = {},
    axisFills = {},
    lockChips = {},
    statusText = "",
    actionMode = "",
    liveVisual = false,
    activeAxis = nil,
    expandToken = 0,
    shakeToken = 0,
}

-- 上一次执行的清理句柄
if _G.__TinyRulerCleanup then
    pcall(_G.__TinyRulerCleanup)
end

-- ------------------------- 动效基础 -------------------------

local activeTweens = setmetatable({}, { __mode = "k" })

local function tw(obj, props, info)
    if not obj or not obj.Parent then return nil end
    local prev = activeTweens[obj]
    if prev then
        pcall(function() prev:Cancel() end)
    end
    local t = TweenService:Create(obj, info or EASE_SNAP, props)
    activeTweens[obj] = t
    t:Play()
    return t
end

local function mk(class, props, parent)
    local inst = Instance.new(class)
    for k, v in pairs(props) do
        -- 单个属性写失败不该拖垮整个界面：记一条 warn，继续往下建
        local ok, err = pcall(function() inst[k] = v end)
        if not ok then
            warn("[TinyRuler] " .. tostring(class) .. "." .. tostring(k) .. " 设置失败：" .. tostring(err))
        end
    end
    if parent then inst.Parent = parent end
    return inst
end

local function corner(obj, r)
    local ok, res = pcall(function()
        local c = Instance.new("UICorner")
        c.CornerRadius = UDim.new(0, r)
        c.Parent = obj
        return c
    end)
    if not ok then warn("[TinyRuler] UICorner 失败：" .. tostring(res)) end
    return ok and res or nil
end

local function stroke(obj, color, transparency, thickness)
    local ok, res = pcall(function()
        local s = Instance.new("UIStroke")
        s.Color = color or Color3.new(1, 1, 1)
        s.Transparency = transparency or 0.8
        s.Thickness = thickness or 1
        s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
        s.Parent = obj
        return s
    end)
    if not ok then warn("[TinyRuler] UIStroke 失败：" .. tostring(res)) end
    return ok and res or nil
end

local function grad(obj, colorSeq, rot, transSeq)
    local ok, res = pcall(function()
        local g = Instance.new("UIGradient")
        g.Color = colorSeq
        g.Rotation = rot or 0
        if transSeq then g.Transparency = transSeq end
        g.Parent = obj
        return g
    end)
    -- 渐变是装饰：失败就退化成纯色，界面照常可用
    if not ok then warn("[TinyRuler] UIGradient 失败：" .. tostring(res)) end
    return ok and res or nil
end

-- 底部提示（定义得早一点，后面三重锁等函数都要用）；hold 是显示秒数
local function toast(msg, hold, kind)
    if not (State.gui and State.toastFrame) then
        print("[TinyRuler] " .. tostring(msg))
        return
    end
    State.toastToken = State.toastToken + 1
    local token = State.toastToken
    local f = State.toastFrame
    local baseY = 10
    local col = PAL.sub
    if kind == "ok" then col = PAL.ok
    elseif kind == "warn" then col = PAL.warn
    elseif kind == "accent" then col = PAL.accent end

    f.Visible = true
    f.Position = UDim2.new(0.5, 0, 1, baseY - 6)
    f.BackgroundTransparency = 1
    State.toastLabel.Text = msg
    State.toastLabel.TextTransparency = 1
    State.toastDot.BackgroundColor3 = col
    State.toastDot.BackgroundTransparency = 1
    if State.toastStroke then State.toastStroke.Transparency = 1 end

    tw(f, { Position = UDim2.new(0.5, 0, 1, baseY), BackgroundTransparency = 0.1 }, EASE_BACK)
    tw(State.toastLabel, { TextTransparency = 0 }, EASE_SNAP)
    tw(State.toastDot, { BackgroundTransparency = 0.15 }, EASE_SNAP)
    if State.toastStroke then tw(State.toastStroke, { Transparency = 0.55 }, EASE_SNAP) end

    task.delay(hold or 2, function()
        if token ~= State.toastToken then return end
        if not (State.toastFrame and State.toastLabel) then return end
        tw(State.toastFrame, { BackgroundTransparency = 1, Position = UDim2.new(0.5, 0, 1, baseY - 4) }, EASE_SOFT)
        tw(State.toastLabel, { TextTransparency = 1 }, EASE_SOFT)
        tw(State.toastDot, { BackgroundTransparency = 1 }, EASE_SOFT)
        if State.toastStroke then tw(State.toastStroke, { Transparency = 1 }, EASE_SOFT) end
        task.delay(0.26, function()
            if token == State.toastToken and State.toastFrame then
                State.toastFrame.Visible = false
            end
        end)
    end)
end

-- 前向声明：逻辑层在提交/拒绝时回调界面反馈
local uiFlashLock, uiFlashSuccess

-- ------------------------- 方块归属 -------------------------

local folderCache = { t = -100, list = {} }

local function myBlockFolders()
    local now = os.clock()
    if now - folderCache.t < 1 then
        return folderCache.list
    end
    local root = workspace:FindFirstChild("Blocks")
    local out = {}
    if not root then
        folderCache.t = now
        folderCache.list = out
        return out
    end
    local seen = {}
    local function add(pl)
        if not pl or seen[pl] then return end
        seen[pl] = true
        local f = root:FindFirstChild(pl.Name)
        if f then table.insert(out, f) end
    end
    add(LP)
    local settings = LP:FindFirstChild("Settings")
    local share = settings and settings:FindFirstChild("ShareBlocks")
    if share and share.Value then
        local team = LP:FindFirstChild("Team")
        local leader = team and team:FindFirstChild("TeamLeader")
        local name = leader and leader.Value
        if name and name ~= LP.Name then
            add(Players:FindFirstChild(tostring(name)))
        end
    end
    folderCache.t = now
    folderCache.list = out
    return out
end

local function isMyFolder(folder)
    if not folder then return false end
    for _, f in ipairs(myBlockFolders()) do
        if f == folder then return true end
    end
    return false
end

-- 从命中的零件向上找「自己的、名字含 Block 的方块 Model」
local function resolveModel(part)
    if not part or not part.Parent then return nil end
    local root = workspace:FindFirstChild("Blocks")
    if not root then return nil end
    local m = part:FindFirstAncestorOfClass("Model")
    local guard = 0
    while m and guard < 8 do
        guard = guard + 1
        if m.Parent and m.Parent.Parent == root then
            if isMyFolder(m.Parent) and string.find(m.Name, "Block") then
                return m
            end
            return nil
        end
        m = m:FindFirstAncestorOfClass("Model")
    end
    return nil
end

local function primaryPart(model)
    if not model then return nil end
    local pp = model.PrimaryPart
    if pp then return pp end
    return model:FindFirstChildWhichIsA("BasePart")
end

-- 是不是纯触摸设备（手机/平板）：这类设备上没有鼠标，用自定义手柄小球
local function mobile()
    return UIS.TouchEnabled   -- Onyx 整合改动：不再要求无鼠标（平板/触控笔会把 MouseEnabled 置真）
end

-- 当前选中的方块：PC 用引擎 Handles 的 Adornee，手机用 State.selPart
local function selPart()
    if State.handles and State.handles.Adornee then
        return State.handles.Adornee
    end
    return State.selPart
end

-- 触摸/移动端：从屏幕坐标发射射线，取命中的零件和法线（mouse.Target 在触屏上不更新）
local function zoneFilter()
    local extra = {}
    for _, v in ipairs(workspace:GetChildren()) do
        if v:IsA("BasePart") and string.find(v.Name, "Zone") then
            table.insert(extra, v)
        end
    end
    return extra
end

local function touchPart(pos)
    local cam = workspace.CurrentCamera
    if not cam then return nil end
    local ok, ray = pcall(function()
        -- input.Position 是「屏幕坐标」（含顶部 GuiInset），必须用 ScreenPointToRay；
        -- ViewportPointToRay 要的是不含 inset 的视口坐标，手机上会整体偏几十像素，
        -- 表现就是「只有特定角度才点得中方块」
        return cam:ScreenPointToRay(pos.X, pos.Y)
    end)
    if not ok or not ray then return nil end
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    local skip = zoneFilter()
    local char = LP.Character
    if char then table.insert(skip, 1, char) end
    params.FilterDescendantsInstances = skip
    local hit = workspace:Raycast(ray.Origin, ray.Direction * 600, params)
    if not hit then return nil end
    return hit.Instance, hit.Normal
end

-- 触摸点是不是落在我们自己的面板上（移动端的 TouchGui 等系统控件不算，它们会误判）
local function guiAt(x, y)
    if not State.gui then return false end
    -- 只认面板本体：Dock 是全屏透明容器，GetGuiObjectsAtPosition 会把「屏幕任何一点」
    -- 都算在 Dock 上；旧版因此把手机上所有触摸都当成点在自己 UI 上，方块完全点不中
    local root = State.root
    if not root then return false end
    local pg = LP:FindFirstChild("PlayerGui")
    if not (pg and pg.GetGuiObjectsAtPosition) then return false end
    local ok, objs = pcall(function()
        return pg:GetGuiObjectsAtPosition(x, y)
    end)
    if not ok or not objs then return false end
    for _, o in ipairs(objs) do
        if o == root or o:IsDescendantOf(root) then return true end
    end
    return false
end

-- ------------------------- 尺寸显示 -------------------------

local function fmt(v)
    return string.format("%.3f", v)
end

-- 胶囊用的紧凑数值：小于 0.1 保留三位，其余两位
local function fmtBrief(v)
    return (v < 0.1) and string.format("%.3f", v) or string.format("%.2f", v)
end

-- ------------------------- 库存 / 消耗 -------------------------

local function buildingParts()
    return RS:FindFirstChild("BuildingParts")
end

-- 单位方块体积（原版 BuildingParts[名].PrimaryPart 的体积）
local function unitVolumeFor(name)
    local bp = buildingParts()
    local m = bp and bp:FindFirstChild(name)
    local pp = m and m.PrimaryPart
    if not pp or not pp:IsA("BasePart") then return nil end
    local s = pp.Size
    return s.X * s.Y * s.Z
end

local function readOwned(pl, name)
    local d = pl and pl:FindFirstChild("Data")
    local v = d and d:FindFirstChild(name)
    if v and v:IsA("ValueBase") then return v.Value end
    return nil
end

local function ownedCountFor(name)
    local v = readOwned(LP, name)
    if v then return v end
    local settings = LP:FindFirstChild("Settings")
    local share = settings and settings:FindFirstChild("ShareBlocks")
    if share and share.Value then
        local team = LP:FindFirstChild("Team")
        local leader = team and team:FindFirstChild("TeamLeader")
        local leaderName = leader and leader.Value
        local pl = leaderName and Players:FindFirstChild(tostring(leaderName))
        return readOwned(pl, name)
    end
    return nil
end

-- 已用掉多少「单位」：原版按体积换算，一个方块至少算 1 个
local function usedUnitsFor(name, unit, exceptModel, replaceSize)
    if not unit or unit <= 0 then return nil end
    local total = 0
    for _, folder in ipairs(myBlockFolders()) do
        for _, m in ipairs(folder:GetChildren()) do
            if m:IsA("Model") and m.Name == name then
                local pp = primaryPart(m)
                if pp then
                    local s = pp.Size
                    if m == exceptModel and replaceSize then
                        s = replaceSize
                    end
                    total = total + math.max(s.X * s.Y * s.Z / unit, 1)
                end
            end
        end
    end
    return total
end

-- ------------------------- 原版的三重锁：区域 / 库存 / 挑战 -------------------------

local function zoneFor()
    local tc = LP.TeamColor
    local name = tc and tostring(tc) or nil
    if not name then return nil end
    return workspace:FindFirstChild(name .. "Zone")
end

-- 和原版 isPartInZone 一致：只看 XZ 是否落在建造区域矩形里
local function pointInZone(p, zone)
    if not zone then return true end
    local pos = typeof(p) == "CFrame" and p.Position or p
    local zp = zone.Position
    local zs = zone.Size
    local x, z = zs.X, zs.Z
    local ry = zone.Rotation and zone.Rotation.Y or 0
    if (ry > 89 and ry < 91) or (ry < -89 and ry > -91) then
        x, z = zs.Z, zs.X
    end
    return pos.X > zp.X - x / 2 and pos.X < zp.X + x / 2
        and pos.Z > zp.Z - z / 2 and pos.Z < zp.Z + z / 2
end

local function facesInZone(cf, size, zone)
    if not zone then return true end
    local pts = {
        cf * CFrame.new(size.X / 2, 0, 0),
        cf * CFrame.new(-size.X / 2, 0, 0),
        cf * CFrame.new(0, size.Y / 2, 0),
        cf * CFrame.new(0, -size.Y / 2, 0),
        cf * CFrame.new(0, 0, size.Z / 2),
        cf * CFrame.new(0, 0, -size.Z / 2),
    }
    for _, p in ipairs(pts) do
        if not pointInZone(p, zone) then return false end
    end
    return true
end

local moduleCache = {}
local moduleFailAt = {}

local function zoneModule(name)
    if moduleCache[name] ~= nil then
        return moduleCache[name] or nil
    end
    -- 失败不永久缓存：执行器里 require 在脚本早期失败一次很常见，
    -- 缓存成 false 会让三重锁静默降级为「零重锁」（本地先放行、服务端再打回）。
    -- 这里改成失败后等 2 秒再试。
    local last = moduleFailAt[name]
    if last and (os.time() - last) < 2 then
        return nil
    end
    local scripts = RS:FindFirstChild("Scripts")
    local target = scripts and scripts:FindFirstChild(name)
    if not target then
        moduleFailAt[name] = os.time()
        return nil
    end
    local ok, mod = pcall(function()
        return require(target)
    end)
    if ok and mod ~= nil then
        moduleCache[name] = mod
        return mod
    end
    moduleFailAt[name] = os.time()
    return nil
end

-- 原版：QuestConditions(zone, 六个面, "", 体积差单位数, player) 六次都要通过
local function questOk(zone, cf, size, deltaVol)
    if not zone then return true end
    local mod = zoneModule("QuestConditions")
    if type(mod) ~= "function" then return true end
    local pts = {
        cf * CFrame.new(size.X / 2, 0, 0),
        cf * CFrame.new(-size.X / 2, 0, 0),
        cf * CFrame.new(0, size.Y / 2, 0),
        cf * CFrame.new(0, -size.Y / 2, 0),
        cf * CFrame.new(0, 0, size.Z / 2),
        cf * CFrame.new(0, 0, -size.Z / 2),
    }
    for _, p in ipairs(pts) do
        local good, res = pcall(mod, zone, p, "", deltaVol, LP)
        if not good or res == false then return false end
    end
    return true
end

-- 原版：ChallengeConditions.blockLimitChallengeReached(player, 体积差单位数)
local function challengeReached(deltaVol)
    local mod = zoneModule("ChallengeConditions")
    if not mod or type(mod.blockLimitChallengeReached) ~= "function" then
        return false
    end
    local good, res = pcall(mod.blockLimitChallengeReached, LP, deltaVol)
    if not good then return false end
    return res == true
end

-- 返回 nil 表示允许这次拖动；返回字符串表示被锁住的原因
local function checkDeny(model, startSize, newSize, newCF)
    if not model or not model.Name then return nil end
    local zone = zoneFor()
    if zone and not facesInZone(newCF, newSize, zone) then
        return "超出建造区域"
    end
    local unit = unitVolumeFor(model.Name)
    local owned = ownedCountFor(model.Name)
    if unit and owned then
        local used = usedUnitsFor(model.Name, unit, model, newSize) or 0
        if owned - used < 0 then
            return "方块库存不足"
        end
    end
    local unitVol = unit or 1
    local deltaVol = (newSize.X * newSize.Y * newSize.Z) / unitVol
        - (startSize.X * startSize.Y * startSize.Z) / unitVol
    if zone and not questOk(zone, newCF, newSize, deltaVol) then
        return "任务条件不满足"
    end
    if challengeReached(deltaVol) then
        return "挑战限制已到上限"
    end
    return nil
end

-- 被锁住时的提示（同一种原因 0.8 秒内只提示一次，避免拖动时刷屏）
local function denyFeedback(reason)
    local now = os.clock()
    if State.lastDeny == reason and now - (State.lastDenyAt or 0) < 0.8 then
        return
    end
    State.lastDeny = reason
    State.lastDenyAt = now
    State.deniedAt = now
    if uiFlashLock then uiFlashLock(reason) end
    toast("已锁住：" .. reason, 2, "warn")
end

-- 方块图片：用 ViewportFrame 渲染 BuildingParts 里的原模型（和原版图标一个来源）
local function refreshIcon(vf, model)
    if not vf then return end
    vf:ClearAllChildren()
    State.iconCam = nil
    if not model then return end
    local bp = buildingParts()
    local src = bp and bp:FindFirstChild(model.Name)
    if not src or not src:IsA("Model") then return end
    local ok, clone = pcall(function()
        return src:Clone()
    end)
    if not ok or not clone then return end
    for _, d in ipairs(clone:GetDescendants()) do
        if d:IsA("Script") or d:IsA("LocalScript") then
            d:Destroy()
        end
    end
    local boxCF, boxSize = clone:GetBoundingBox()
    local r = math.max(boxSize.X, boxSize.Y, boxSize.Z)
    if r <= 0 then r = 2 end
    pcall(function()
        -- 把包围盒中心摆到原点，转台相机才绕得正
        clone:PivotTo(clone:GetPivot() - boxCF.Position)
    end)
    clone.Parent = vf
    local cam = Instance.new("Camera")
    cam.FieldOfView = 33
    cam.Parent = vf
    vf.CurrentCamera = cam
    State.iconCam = cam
    State.iconRadius = r * 2.6
    State.iconLift = r * 0.62
    -- 换方块/重建时保留已旋转到的角度，别让转台图标跳回起点
    if not State.iconAngle then
        State.iconAngle = math.rad(38)
    end
    cam.CFrame = CFrame.lookAt(
        Vector3.new(math.cos(State.iconAngle) * State.iconRadius, State.iconLift or 0, math.sin(State.iconAngle) * State.iconRadius),
        Vector3.new(0, 0, 0)
    )
end

local function getAxis(v, axis)
    if axis == "X" then return v.X end
    if axis == "Y" then return v.Y end
    return v.Z
end

local function withAxis(v, axis, val)
    if axis == "X" then return Vector3.new(val, v.Y, v.Z) end
    if axis == "Y" then return Vector3.new(v.X, val, v.Z) end
    return Vector3.new(v.X, v.Y, val)
end

local function axisCFrame(axis, amount)
    if axis == "X" then return CFrame.new(amount, 0, 0) end
    if axis == "Y" then return CFrame.new(0, amount, 0) end
    return CFrame.new(0, 0, amount)
end

-- ------------------------- UI -------------------------

-- 前向声明：手机端「开始缩放」按钮会调用它（真正赋值在 ensureHandles 之后）
local startScaleMode
local connectPlace

-- 前向声明：构建期写、运行期用的界面函数
local buildGui, updateGui, tickGui
local setExpanded, setCustomOpen, setStepUI, applyActionMode, playEntrance, playExit
local setChevronState

-- 按视口自适应缩放
-- Roblox 的 ViewportSize 已经是「逻辑像素」（引擎按设备 DPI 折算过），
-- 所以不必也不该去读物理分辨率；真正决定观感的是「可用宽 / 可用高」两个约束：
--   1) 面板宽度目标 ≈ 可用宽的 1/3（过宽就挡建造区）；
--   2) 面板高度不能超过可用高的约一半（短屏机器要缩）；
--   3) 顶部 GUI inset 吃掉的高度要扣掉，否则 320 高的机型会算大。
local BAND_COMPACT, BAND_NORMAL, BAND_WIDE = 1, 2, 3

local function computeScale(vp, mob, inset)
    if not mob then
        return math.clamp(vp.Y / 1050, 0.84, 1.12), BAND_NORMAL
    end
    local insetY = (inset and inset.Y) or 0
    local usableX = math.max(240, vp.X)
    local usableY = math.max(180, vp.Y - insetY)
    local band = BAND_NORMAL
    if usableX < 720 then
        band = BAND_COMPACT
    elseif usableX >= 1100 then
        band = BAND_WIDE
    end
    local refX = (band == BAND_WIDE) and 1060 or 980
    local sW = usableX / refX       -- 宽：面板占 1/3
    local sH = usableY / 400        -- 高：面板不超过可用高的 ~47%
    local hi = (band == BAND_WIDE) and 1.08 or 1.04
    local s = math.clamp(math.min(sW, sH), 0.80, hi)
    if vp.X < vp.Y then
        -- 竖屏兜底：宽只有 360~430，只按宽度算，避免整块糊在脸上
        s = math.clamp(usableX / 560, 0.62, 0.92)
    end
    return s, band
end

local function updateUiScale()
    if not State.uiScale then return end
    local cam = workspace.CurrentCamera
    if not cam then return end
    local vp = cam.ViewportSize
    local inset = GuiService:GetGuiInset()
    local s, band = computeScale(vp, State.isMobile, inset)
    -- 重建触发只认「真的变了」的情况：档位变化，或手机上的顶栏高度变化
    -- （PC 的 TOPT 固定 0，不依赖 inset，别被它牵连）。
    -- 再要求连续两帧确认 + 0.35 秒冷却，避免 inset 抖 1px 就拆掉整块界面。
    if State.metrics then
        local want = (State.metrics.band ~= band)
            or (State.isMobile and (State.metrics.insetY or 0) ~= inset.Y)
        if want then
            State.bandHits = (State.bandHits or 0) + 1
            local nowMs = DateTime.now().UnixTimestampMillis
            if State.bandHits >= 2 and (nowMs - (State.lastRebuildAt or 0)) >= 350 then
                State.pendingBand = band
            end
        else
            -- 又转回原档位：撤回还没消费的 pendingBand（重建是同步的，
            -- 清掉不会打断进行中的重建），否则松手后会莫名重排闪一下
            State.bandHits = 0
            State.pendingBand = nil
            State.rebuildFails = 0
        end
    end
    if math.abs((State.uiScaleValue or 0) - s) > 0.008 then
        State.uiScaleValue = s
        State.uiScale.Scale = s
    end
end

local function makeChevron(parent, px, py, sz)
    local b = mk("TextButton", {
        Size = UDim2.fromOffset(sz, sz),
        Position = UDim2.fromOffset(px, py),
        BackgroundColor3 = Color3.new(1, 1, 1),
        BackgroundTransparency = 1,
        Text = "",
        AutoButtonColor = false,
        ZIndex = 6,
    }, parent)
    corner(b, 6)
    local bw = math.max(6, math.floor(sz * 0.30))
    -- 横向箭头：两根短杠上下叠放、各转 45°，合起来是 › / ‹
    local a = mk("Frame", {
        Size = UDim2.fromOffset(bw, 1.4),
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.new(0.5, 2, 0.5, -2),
        Rotation = 45,
        BackgroundColor3 = PAL.sub,
        BorderSizePixel = 0,
        ZIndex = 6,
    }, b)
    local c = mk("Frame", {
        Size = UDim2.fromOffset(bw, 1.4),
        AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.new(0.5, 2, 0.5, 2),
        Rotation = -45,
        BackgroundColor3 = PAL.sub,
        BorderSizePixel = 0,
        ZIndex = 6,
    }, b)
    b.MouseEnter:Connect(function()
        tw(a, { BackgroundColor3 = PAL.text }, EASE_SOFT)
        tw(c, { BackgroundColor3 = PAL.text }, EASE_SOFT)
        tw(b, { BackgroundTransparency = 0.92 }, EASE_SOFT)
    end)
    b.MouseLeave:Connect(function()
        tw(a, { BackgroundColor3 = PAL.sub }, EASE_SOFT)
        tw(c, { BackgroundColor3 = PAL.sub }, EASE_SOFT)
        tw(b, { BackgroundTransparency = 1 }, EASE_SOFT)
    end)
    return { btn = b, a = a, b = c }
end

setChevronState = function(c, open, animate)
    if not c then return end
    -- 收起 = ›（向右展开）；展开 = ‹（向左收起）
    local dx = open and -2 or 2
    local r1 = open and -45 or 45
    local r2 = open and 45 or -45
    local info = animate and TweenInfo.new(0.34, Enum.EasingStyle.Quart, Enum.EasingDirection.Out) or TweenInfo.new(0)
    tw(c.a, { Position = UDim2.new(0.5, dx, 0.5, -2), Rotation = r1 }, info)
    tw(c.b, { Position = UDim2.new(0.5, dx, 0.5, 2), Rotation = r2 }, info)
end

buildGui = function()
    if State.gui then return end
    State.buildOk = false
    local pg = LP:WaitForChild("PlayerGui")
    local old = pg:FindFirstChild("TinyRulerGui")
    if old then old:Destroy() end

    local mob = mobile()
    local cam = workspace.CurrentCamera
    local vp = (cam and cam.ViewportSize) or Vector2.new(1280, 720)
    local inset = GuiService:GetGuiInset()
    local scale, band = computeScale(vp, mob, inset)
    -- 电脑：贴左、垂直居中；手机：贴左、靠上（面板太宽，居中是会挡住建造区）
    local LEFT = mob and 10 or 12
    local AY   = mob and 0 or 0.5
    local TOPT = mob and (inset.Y + 8) or 0

    -- ---- 尺寸体系（逻辑像素，由 UIScale 缩放）----
    -- v3.4 三档：紧凑（可用宽 <720）/ 标准 / 宽屏（>=1100），高度统一 190，只有宽度与内边距换档
    local W     = mob and 310 or 360
    local HCOL  = mob and 42 or 44
    local WCOL  = mob and 268 or 270
    local PAD   = mob and 12 or 16
    if mob and band == BAND_COMPACT then
        W, WCOL, PAD = 290, 250, 11
    elseif mob and band == BAND_WIDE then
        W, WCOL, PAD = 342, 296, 14
    end
    local INNER = W - PAD * 2

    local HEAD_Y = mob and 5 or 11
    local HEAD_H = mob and 26 or 26
    local DIV1   = HEAD_Y + HEAD_H + 4
    local HERO_Y = DIV1 + (mob and 7 or 8)
    local HERO_H = mob and 58 or 74
    local DIV2   = HERO_Y + HERO_H + 4
    local STAT_Y = DIV2 + 6
    local STAT_H = 22
    local SEG_Y  = mob and (DIV2 + 5) or (STAT_Y + STAT_H + 6)
    local SEG_H  = mob and 30 or 28
    local CUS_Y  = SEG_Y + SEG_H + 6
    local CUS_H  = mob and 22 or 24
    local ACT_Y  = CUS_Y + (mob and 7 or 8)
    local ACT_Y2 = CUS_Y + CUS_H + (mob and 7 or 8)
    local ACT_H  = mob and 32 or 34
    local FOOT_Y = CUS_Y + CUS_H + 8
    local FOOT_H = 16
    local HEXP   = mob and (ACT_Y + ACT_H + 6) or (FOOT_Y + FOOT_H + 12)
    local HEXP2  = mob and (ACT_Y2 + ACT_H + 6) or HEXP

    State.isMobile = mob
    State.customOpen = false
    State.actionMode = ""
    State.liveVisual = false
    State.activeAxis = nil
    State.metrics = {
        mob = mob, band = band, W = W, wcol = WCOL, hcol = HCOL, hexp = HEXP, hexpcus = HEXP2,
        pad = PAD, inner = INNER, left = LEFT, ay = AY, scale = scale,
        actY = ACT_Y, actY2 = ACT_Y2, insetY = inset.Y,
    }

    local gui = Instance.new("ScreenGui")
    gui.Name = "TinyRulerGui"
    gui.ResetOnSpawn = false
    gui.IgnoreGuiInset = true
    gui.DisplayOrder = 120
    gui.Enabled = false
    gui.Parent = pg
    State.gui = gui

    local dock = mk("Frame", {
        Name = "Dock",
        Size = UDim2.new(1, 0, 1, 0),
        Position = UDim2.new(0, 0, 0, 0),
        BackgroundTransparency = 1,
    }, gui)
    State.dock = dock

    local root = mk("Frame", {
        Name = "Root",
        AnchorPoint = Vector2.new(0, AY),
        Position = UDim2.new(0, LEFT, AY, TOPT),
        Size = UDim2.fromOffset(WCOL, HCOL),
        BackgroundTransparency = 1,
        ClipsDescendants = false,
        Active = true,
    }, dock)
    local us = Instance.new("UIScale")
    us.Scale = scale
    us.Parent = root
    State.uiScale = us
    State.uiScaleValue = scale
    State.root = root
    State.expanded = false

    local panel = mk("Frame", {
        Name = "Panel",
        Size = UDim2.new(1, 0, 1, 0),
        BackgroundColor3 = PAL.panel,
        BackgroundTransparency = 0.05,
        ClipsDescendants = true,
        Active = true,
        ZIndex = 1,
    }, root)
    corner(panel, mob and 14 or 16)
    -- 面板自带纵向渐变，圆角内不露边
    grad(panel, ColorSequence.new({
        ColorSequenceKeypoint.new(0, Color3.fromRGB(27, 32, 40)),
        ColorSequenceKeypoint.new(0.55, Color3.fromRGB(16, 19, 24)),
        ColorSequenceKeypoint.new(1, Color3.fromRGB(12, 14, 18)),
    }), 90)
    State.panelFrame = panel
    State.panelStroke = stroke(panel, Color3.new(1, 1, 1), 0.82, 1)

    -- ---- Body（展开态）----
    local body = mk("Frame", {
        Name = "Body",
        AnchorPoint = Vector2.new(0, 0),
        Position = UDim2.fromOffset(0, 0),
        Size = UDim2.fromOffset(W, HEXP),
        BackgroundTransparency = 1,
        Visible = false,
        ZIndex = 2,
    }, panel)
    State.body = body

    local function divider(y)
        local d = mk("Frame", {
            Size = UDim2.new(0, W, 0, 1),
            Position = UDim2.fromOffset(0, y),
            BackgroundColor3 = PAL.line,
            BorderSizePixel = 0,
            ZIndex = 1,
        }, body)
        grad(d, ColorSequence.new(PAL.line), 0, NumberSequence.new({
            NumberSequenceKeypoint.new(0, 1),
            NumberSequenceKeypoint.new(0.22, 0.9),
            NumberSequenceKeypoint.new(0.78, 0.9),
            NumberSequenceKeypoint.new(1, 1),
        }))
        return d
    end
    divider(DIV1)
    divider(DIV2)

    -- ---- 顶栏 ----
    local head = mk("Frame", {
        Size = UDim2.fromOffset(INNER, HEAD_H),
        Position = UDim2.fromOffset(PAD, HEAD_Y),
        BackgroundTransparency = 1,
        ZIndex = 3,
    }, body)

    local mark = mk("Frame", {
        Size = UDim2.fromOffset(9, 9),
        Position = UDim2.fromOffset(0, math.floor((HEAD_H - 9) / 2)),
        BackgroundColor3 = PAL.accent,
        BackgroundTransparency = 0.1,
        BorderSizePixel = 0,
        ZIndex = 3,
    }, head)
    corner(mark, 2.5)
    grad(mark, ColorSequence.new(PAL.accent, PAL.accent2), 45)
    mk("Frame", { Size = UDim2.fromOffset(4, 1), Position = UDim2.fromOffset(2.5, 3), BackgroundColor3 = Color3.new(1, 1, 1), BackgroundTransparency = 0.45, BorderSizePixel = 0 }, mark)
    mk("Frame", { Size = UDim2.fromOffset(4, 1), Position = UDim2.fromOffset(2.5, 5.5), BackgroundColor3 = Color3.new(1, 1, 1), BackgroundTransparency = 0.45, BorderSizePixel = 0 }, mark)
    State.markDot = mark

    local title = mk("TextLabel", {
        Size = UDim2.fromOffset(mob and 74 or 110, HEAD_H),
        Position = UDim2.fromOffset(15, 0),
        BackgroundTransparency = 1,
        Text = "TINY RULER",
        Font = Enum.Font.GothamBold,
        TextSize = mob and 11 or 12,
        TextColor3 = PAL.text,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Center,
    }, head)

    local badge = mk("TextLabel", {
        Size = UDim2.fromOffset(mob and 24 or 27, 15),
        Position = UDim2.fromOffset(15 + (mob and 70 or 84), math.floor((HEAD_H - 15) / 2)),
        BackgroundColor3 = Color3.new(1, 1, 1),
        BackgroundTransparency = 0.92,
        BorderSizePixel = 0,
        Text = "v" .. VERSION,
        Font = Enum.Font.GothamBold,
        TextSize = 9,
        TextColor3 = PAL.sub,
        ZIndex = 3,
    }, head)
    corner(badge, 5)

    local status = mk("TextLabel", {
        AnchorPoint = Vector2.new(1, 0.5),
        Position = UDim2.new(1, mob and -32 or -34, 0.5, 0),
        Size = UDim2.fromOffset(mob and 52 or 56, 16),
        BackgroundColor3 = Color3.new(1, 1, 1),
        BackgroundTransparency = 0.93,
        BorderSizePixel = 0,
        Text = "待选",
        Font = Enum.Font.GothamBold,
        TextSize = 9,
        TextColor3 = PAL.faint,
        ZIndex = 3,
    }, head)
    corner(status, 8)
    stroke(status, Color3.new(1, 1, 1), 0.86, 1)
    State.statusLabel = status

    local headChev = makeChevron(head, INNER - (mob and 26 or 24), math.floor((HEAD_H - (mob and 26 or 24)) / 2), mob and 26 or 24)
    State.headChev = headChev

    -- ---- 主视觉：图标 + 三轴 ----
    local hero = mk("Frame", {
        Size = UDim2.fromOffset(INNER, HERO_H),
        Position = UDim2.fromOffset(PAD, HERO_Y),
        BackgroundTransparency = 1,
        ZIndex = 3,
    }, body)

    local ICON = mob and ((band == BAND_COMPACT and 34) or (band == BAND_WIDE and 40) or 36) or 52
    local iconClip = mk("Frame", {
        Name = "Icon",
        Size = UDim2.fromOffset(ICON, ICON),
        Position = UDim2.fromOffset(0, 0),
        BackgroundColor3 = PAL.void,
        BackgroundTransparency = 0.1,
        BorderSizePixel = 0,
        ClipsDescendants = true,
        ZIndex = 3,
    }, hero)
    corner(iconClip, mob and 9 or 12)
    stroke(iconClip, Color3.new(1, 1, 1), 0.86, 1)

    local vf = mk("ViewportFrame", {
        Size = UDim2.new(1, -4, 1, -4),
        Position = UDim2.fromOffset(2, 2),
        BackgroundTransparency = 1,
        Ambient = Color3.fromRGB(178, 188, 200),
        LightColor = Color3.fromRGB(255, 255, 255),
        ZIndex = 3,
    }, iconClip)
    State.iconFrame = vf

    local META_X = ICON + 12
    local META_W = INNER - META_X

    local nameL = mk("TextLabel", {
        Size = UDim2.fromOffset(META_W - (mob and 110 or 0), 16),
        Position = UDim2.fromOffset(META_X, 0),
        BackgroundTransparency = 1,
        Text = "点击方块开始",
        Font = Enum.Font.GothamBold,
        TextSize = mob and 11 or 13,
        TextColor3 = PAL.text,
        TextTruncate = Enum.TextTruncate.AtEnd,
        TextXAlignment = Enum.TextXAlignment.Left,
        ZIndex = 3,
    }, hero)
    State.nameLabel = nameL

    local ROW_H = mob and 12 or 15
    local ROW_GAP = mob and 2 or 3
    local ROW_Y = mob and 16 or 18
    local VALUE_W = mob and 54 or 72
    local BAR_X = mob and 13 or 14
    State.barW = META_W - BAR_X - VALUE_W
    State.barH = 4
    local axisColor = { x = PAL.ax, y = PAL.ay, z = PAL.az }

    for i, ax in ipairs(AXIS_ORDER) do
        local y0 = ROW_Y + (i - 1) * (ROW_H + ROW_GAP)
        local row = mk("Frame", {
            Size = UDim2.fromOffset(META_W, ROW_H),
            Position = UDim2.fromOffset(META_X, y0),
            BackgroundTransparency = 1,
            ZIndex = 3,
        }, hero)
        local lb = mk("TextLabel", {
            Size = UDim2.fromOffset(10, ROW_H),
            Position = UDim2.fromOffset(0, 0),
            BackgroundTransparency = 1,
            Text = string.upper(ax),
            Font = Enum.Font.GothamBold,
            TextSize = 9,
            TextColor3 = axisColor[ax],
            TextXAlignment = Enum.TextXAlignment.Left,
            ZIndex = 3,
        }, row)
        local track = mk("Frame", {
            Size = UDim2.new(1, -(BAR_X + VALUE_W), 0, 4),
            Position = UDim2.fromOffset(BAR_X, math.floor((ROW_H - 4) / 2)),
            BackgroundColor3 = Color3.new(1, 1, 1),
            BackgroundTransparency = 0.93,
            BorderSizePixel = 0,
            ZIndex = 3,
        }, row)
        corner(track, 2)
        local fill = mk("Frame", {
            Size = UDim2.new(0, 0, 1, 0),
            BackgroundColor3 = axisColor[ax],
            BackgroundTransparency = 0.2,
            BorderSizePixel = 0,
            ZIndex = 3,
        }, track)
        corner(fill, 2)
        local val = mk("TextLabel", {
            Size = UDim2.fromOffset(VALUE_W, ROW_H),
            Position = UDim2.new(1, -VALUE_W, 0, 0),
            BackgroundTransparency = 1,
            Text = "—",
            Font = Enum.Font.GothamBold,
            TextSize = mob and 11 or 12,
            TextColor3 = PAL.text,
            TextXAlignment = Enum.TextXAlignment.Right,
            ZIndex = 3,
        }, row)
        State.axisValueLabels[ax] = val
        State.axisFills[ax] = fill
    end

    -- ---- 手机：库存 / 本次 并进标题行右侧（省一行高度）----
    if mob then
        local line = mk("TextLabel", {
            AnchorPoint = Vector2.new(1, 0),
            Size = UDim2.fromOffset(110, 15),
            Position = UDim2.new(1, 0, 0, 0),
            BackgroundTransparency = 1,
            Text = "库存 — · 本次 —",
            Font = Enum.Font.Gotham,
            TextSize = 9,
            TextColor3 = PAL.sub,
            TextXAlignment = Enum.TextXAlignment.Right,
            ZIndex = 3,
        }, hero)
        State.mobileStat = line
    end

    -- ---- 库存 / 消耗（PC）----
    if not mob then
        local stats = mk("Frame", {
            Size = UDim2.fromOffset(INNER, STAT_H),
            Position = UDim2.fromOffset(PAD, STAT_Y),
            BackgroundTransparency = 1,
            ZIndex = 3,
        }, body)

        mk("TextLabel", {
            Size = UDim2.fromOffset(28, STAT_H),
            Position = UDim2.fromOffset(0, 0),
            BackgroundTransparency = 1,
            Text = "库存",
            Font = Enum.Font.Gotham,
            TextSize = 10,
            TextColor3 = PAL.faint,
            TextXAlignment = Enum.TextXAlignment.Left,
        }, stats)
        local stock = mk("TextLabel", {
            Size = UDim2.fromOffset(60, STAT_H),
            Position = UDim2.fromOffset(30, 0),
            BackgroundTransparency = 1,
            Text = "—",
            Font = Enum.Font.GothamBold,
            TextSize = 13,
            TextColor3 = PAL.text,
            TextXAlignment = Enum.TextXAlignment.Left,
        }, stats)
        State.stockValue = stock

        local d1 = mk("Frame", {
            Size = UDim2.fromOffset(1, 14),
            Position = UDim2.fromOffset(104, 4),
            BackgroundColor3 = Color3.new(1, 1, 1),
            BackgroundTransparency = 0.86,
            BorderSizePixel = 0,
        }, stats)
        corner(d1, 0)

        mk("TextLabel", {
            Size = UDim2.fromOffset(46, STAT_H),
            Position = UDim2.fromOffset(116, 0),
            BackgroundTransparency = 1,
            Text = "本次消耗",
            Font = Enum.Font.Gotham,
            TextSize = 10,
            TextColor3 = PAL.faint,
            TextXAlignment = Enum.TextXAlignment.Left,
        }, stats)
        local cost = mk("TextLabel", {
            Size = UDim2.fromOffset(60, STAT_H),
            Position = UDim2.fromOffset(166, 0),
            BackgroundTransparency = 1,
            Text = "—",
            Font = Enum.Font.GothamBold,
            TextSize = 13,
            TextColor3 = PAL.text,
            TextXAlignment = Enum.TextXAlignment.Left,
        }, stats)
        State.costValue = cost

        local rdot = mk("Frame", {
            Size = UDim2.fromOffset(4, 4),
            Position = UDim2.fromOffset(INNER - 30, 9),
            BackgroundColor3 = PAL.ok,
            BackgroundTransparency = 0.2,
        }, stats)
        corner(rdot, 2)
        local rlabel = mk("TextLabel", {
            Size = UDim2.fromOffset(24, STAT_H),
            Position = UDim2.fromOffset(INNER - 22, 0),
            BackgroundTransparency = 1,
            Text = "RF",
            Font = Enum.Font.GothamBold,
            TextSize = 9,
            TextColor3 = PAL.faint,
            TextXAlignment = Enum.TextXAlignment.Left,
        }, stats)
        State.rfDot = rdot
        State.rfLabel = rlabel
    end

    -- ---- 步长分段控件 ----
    local seg = mk("Frame", {
        Size = UDim2.fromOffset(INNER, SEG_H),
        Position = UDim2.fromOffset(PAD, SEG_Y),
        BackgroundColor3 = PAL.void,
        BackgroundTransparency = 0.15,
        BorderSizePixel = 0,
        ZIndex = 3,
        ClipsDescendants = true,
    }, body)
    corner(seg, 9)
    stroke(seg, Color3.new(1, 1, 1), 0.9, 1)

    local TH = SEG_H - 6
    State.stepChips = {}
    local defs = { { "自由", 0 }, { "0.005", 0.005 }, { "0.01", 0.01 }, { "0.05", 0.05 }, { "0.1", 0.1 }, { "自定", nil } }
    -- 紧凑档只放 5 个（去掉 0.05）：屏太小还塞 6 个，chip 宽度会掉到 40 以下，点不准
    if mob and band == BAND_COMPACT then
        table.remove(defs, 4)
    end
    local NCHIP = #defs
    State.customIdx = NCHIP
    local CHIP_W = math.floor((INNER - 6 - (NCHIP - 1) * 2) / NCHIP)
    local thumb = mk("Frame", {
        Size = UDim2.fromOffset(CHIP_W, TH),
        Position = UDim2.fromOffset(3, 3),
        BackgroundColor3 = PAL.accent,
        BackgroundTransparency = 0.86,
        BorderSizePixel = 0,
        ZIndex = 4,
    }, seg)
    corner(thumb, 7)
    stroke(thumb, PAL.accent, 0.62, 1)
    State.stepThumb = thumb
    State.chipW = CHIP_W
    State.thumbH = TH

    for i, def in ipairs(defs) do
        local x = 3 + (i - 1) * (CHIP_W + 2)
        local b = mk("TextButton", {
            Size = UDim2.fromOffset(CHIP_W, TH),
            Position = UDim2.fromOffset(x, 3),
            BackgroundColor3 = Color3.new(1, 1, 1),
            BackgroundTransparency = 1,
            BorderSizePixel = 0,
            Text = def[1],
            Font = Enum.Font.GothamBold,
            TextSize = 10,
            TextColor3 = PAL.sub,
            AutoButtonColor = false,
            ZIndex = 5,
        }, seg)
        b.MouseEnter:Connect(function()
            if mobile() then return end
            tw(b, { BackgroundTransparency = 0.93 }, EASE_SOFT)
        end)
        b.MouseLeave:Connect(function()
            tw(b, { BackgroundTransparency = 1 }, EASE_SOFT)
        end)
        b.MouseButton1Click:Connect(function()
            if def[2] ~= nil then
                State.step = def[2]
                setStepUI(def[2], false)
                if State.customBox then State.customBox.Text = "" end
                if State.isMobile then setCustomOpen(false) end
            else
                if State.isMobile then setCustomOpen(true) end
                setStepUI(nil, true)
                task.delay(0.14, function()
                    if State.customBox and State.customBox.Parent then
                        pcall(function() State.customBox:CaptureFocus() end)
                    end
                end)
            end
        end)
        table.insert(State.stepChips, { btn = b, value = def[2], label = def[1] })
    end

    -- ---- 自定义步长 ----
    local cus = mk("Frame", {
        Size = UDim2.fromOffset(INNER, CUS_H),
        Position = UDim2.fromOffset(PAD, CUS_Y),
        BackgroundTransparency = 1,
        Visible = not mob,
        ZIndex = 3,
    }, body)
    State.customRow = cus

    mk("TextLabel", {
        Size = UDim2.fromOffset(mob and 42 or 46, CUS_H),
        Position = UDim2.fromOffset(0, 0),
        BackgroundTransparency = 1,
        Text = "自定义",
        Font = Enum.Font.Gotham,
        TextSize = mob and 9 or 10,
        TextColor3 = PAL.faint,
        TextXAlignment = Enum.TextXAlignment.Left,
    }, cus)

    local field = mk("Frame", {
        Size = UDim2.fromOffset(mob and 104 or 112, mob and 20 or 22),
        Position = UDim2.fromOffset(mob and 46 or 48, 1),
        BackgroundColor3 = PAL.void,
        BackgroundTransparency = 0.2,
        BorderSizePixel = 0,
        ZIndex = 3,
    }, cus)
    corner(field, 6)
    State.customField = field
    State.customStroke = stroke(field, Color3.new(1, 1, 1), 0.88, 1)

    local box = mk("TextBox", {
        Size = UDim2.new(1, -16, 1, 0),
        Position = UDim2.fromOffset(8, 0),
        BackgroundTransparency = 1,
        Text = "",
        PlaceholderText = "例如 0.02",
        PlaceholderColor3 = PAL.faint,
        Font = Enum.Font.Gotham,
        TextSize = mob and 10 or 11,
        TextColor3 = PAL.text,
        TextXAlignment = Enum.TextXAlignment.Left,
        ClearTextOnFocus = false,
        ZIndex = 3,
    }, field)
    State.customBox = box

    mk("TextLabel", {
        Size = UDim2.new(1, mob and -156 or -168, 0, CUS_H),
        Position = UDim2.fromOffset(mob and 154 or 166, 0),
        BackgroundTransparency = 1,
        Text = mob and "下限 0.005" or "下限 0.005 · 回车生效",
        Font = Enum.Font.Gotham,
        TextSize = 9,
        TextColor3 = PAL.faint,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd,
    }, cus)

    local function applyCustomStep()
        local txt = (box.Text or ""):gsub("%s", "")
        if txt == "" then return end
        local v = tonumber(txt)
        if not v or v ~= v or v == math.huge or v == -math.huge then
            toast("请输入数字，例如 0.02", 2, "warn")
            box.Text = ""
            return
        end
        if v < MIN_SIZE then
            v = MIN_SIZE
        end
        v = math.floor(v * 100000) / 100000
        box.Text = tostring(v)
        State.step = v
        setStepUI(v, true)
        toast("步长已设为 " .. tostring(v), 1.6, "ok")
    end
    box.FocusLost:Connect(applyCustomStep)

    -- ---- 手机端 CTA ----
    if mob then
        local act = mk("Frame", {
            Size = UDim2.fromOffset(INNER, ACT_H),
            Position = UDim2.fromOffset(PAD, ACT_Y),
            BackgroundTransparency = 1,
            ZIndex = 3,
        }, body)
        State.actionRow = act

        local glow = mk("Frame", {
            Size = UDim2.new(1, 10, 1, 10),
            Position = UDim2.fromOffset(-5, -5),
            BackgroundColor3 = PAL.accent,
            BackgroundTransparency = 1,
            BorderSizePixel = 0,
        }, act)
        corner(glow, 14)
        State.actionGlow = glow

        local btn = mk("TextButton", {
            Size = UDim2.fromOffset(INNER, ACT_H),
            BackgroundColor3 = PAL.void,
            BackgroundTransparency = 0.12,
            BorderSizePixel = 0,
            Text = "",
            AutoButtonColor = false,
            ClipsDescendants = true,
            ZIndex = 4,
        }, act)
        corner(btn, 10)
        stroke(btn, Color3.new(1, 1, 1), 0.88, 1)
        State.actionBtn = btn

        local accentLayer = mk("Frame", {
            Size = UDim2.new(1, 0, 1, 0),
            BackgroundColor3 = PAL.accent,
            BackgroundTransparency = 1,
            BorderSizePixel = 0,
            ZIndex = 4,
        }, btn)
        corner(accentLayer, 10)
        grad(accentLayer, ColorSequence.new({
            ColorSequenceKeypoint.new(0, Color3.fromRGB(38, 141, 178)),
            ColorSequenceKeypoint.new(1, Color3.fromRGB(47, 174, 150)),
        }), 12)
        State.actionAccent = accentLayer

        local al = mk("TextLabel", {
            Size = UDim2.new(1, 0, 1, 0),
            BackgroundTransparency = 1,
            Text = "点选一个方块",
            Font = Enum.Font.GothamBold,
            TextSize = 12,
            TextColor3 = PAL.faint,
            ZIndex = 5,
        }, btn)
        State.actionLabel = al

        local bs = Instance.new("UIScale")
        bs.Parent = btn
        State.actionScale = bs

        btn.MouseButton1Down:Connect(function()
            tw(bs, { Scale = 0.97 }, EASE_SOFT)
        end)
        btn.MouseButton1Up:Connect(function()
            tw(bs, { Scale = 1 }, TweenInfo.new(0.3, Enum.EasingStyle.Back, Enum.EasingDirection.Out))
        end)
        btn.MouseLeave:Connect(function()
            tw(bs, { Scale = 1 }, EASE_SOFT)
        end)
        btn.MouseButton1Click:Connect(function()
            if State.actionMode == "ready" and startScaleMode then
                startScaleMode()
            end
        end)
    else
        -- ---- 底部：三重锁 + 提示 ----
        local foot = mk("Frame", {
            Size = UDim2.fromOffset(INNER, FOOT_H),
            Position = UDim2.fromOffset(PAD, FOOT_Y),
            BackgroundTransparency = 1,
            ZIndex = 3,
        }, body)
        State.footer = foot

        local lockDefs = { { "zone", "区域" }, { "inv", "库存" }, { "quest", "挑战" } }
        for i, def in ipairs(lockDefs) do
            local x = (i - 1) * 54
            local dot = mk("Frame", {
                Size = UDim2.fromOffset(4, 4),
                Position = UDim2.fromOffset(x, 7),
                BackgroundColor3 = PAL.faint,
                BackgroundTransparency = 0.25,
                BorderSizePixel = 0,
            }, foot)
            corner(dot, 2)
            local lb = mk("TextLabel", {
                Size = UDim2.fromOffset(44, FOOT_H),
                Position = UDim2.fromOffset(x + 8, 0),
                BackgroundTransparency = 1,
                Text = def[2],
                Font = Enum.Font.Gotham,
                TextSize = 9,
                TextColor3 = PAL.faint,
                TextXAlignment = Enum.TextXAlignment.Left,
            }, foot)
            State.lockChips[def[1]] = { dot = dot, label = lb }
        end

        local hint = mk("TextLabel", {
            AnchorPoint = Vector2.new(1, 0.5),
            Position = UDim2.new(1, 0, 0.5, 0),
            Size = UDim2.fromOffset(210, FOOT_H),
            BackgroundTransparency = 1,
            Text = "点选方块开始",
            Font = Enum.Font.Gotham,
            TextSize = 9,
            TextColor3 = PAL.faint,
            TextXAlignment = Enum.TextXAlignment.Right,
            TextTruncate = Enum.TextTruncate.AtEnd,
        }, foot)
        State.hintLabel = hint
    end

    -- ---- 顶部光缝 + 成功扫光 ----
    local seam = mk("Frame", {
        Size = UDim2.new(1, -32, 0, 1),
        Position = UDim2.fromOffset(16, 0),
        BackgroundColor3 = PAL.accent,
        BackgroundTransparency = 0.55,
        BorderSizePixel = 0,
        ZIndex = 7,
    }, panel)
    grad(seam, ColorSequence.new({
        ColorSequenceKeypoint.new(0, PAL.accent2),
        ColorSequenceKeypoint.new(0.5, PAL.accent),
        ColorSequenceKeypoint.new(1, PAL.accent2),
    }), 0, NumberSequence.new({
        NumberSequenceKeypoint.new(0, 0.72),
        NumberSequenceKeypoint.new(0.5, 0.06),
        NumberSequenceKeypoint.new(1, 0.72),
    }))
    State.seam = seam

    -- ---- 左侧竖光轨：贴边停靠的「锚」（只随展开态出现）----
    local lseam = mk("Frame", {
        Size = UDim2.new(0, 1, 1, -32),
        Position = UDim2.fromOffset(1, 16),
        BackgroundColor3 = PAL.accent,
        BackgroundTransparency = 0.55,
        BorderSizePixel = 0,
        ZIndex = 1,
    }, body)
    grad(lseam, ColorSequence.new({
        ColorSequenceKeypoint.new(0, PAL.accent2),
        ColorSequenceKeypoint.new(0.5, PAL.accent),
        ColorSequenceKeypoint.new(1, PAL.accent2),
    }), 90, NumberSequence.new({
        NumberSequenceKeypoint.new(0, 0.6),
        NumberSequenceKeypoint.new(0.5, 0.05),
        NumberSequenceKeypoint.new(1, 0.6),
    }))
    State.lseam = lseam

    local sweep = mk("Frame", {
        Size = UDim2.fromOffset(140, 2),
        Position = UDim2.new(0, -140, 0, 0),
        BackgroundColor3 = PAL.accent2,
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ZIndex = 8,
    }, panel)
    grad(sweep, ColorSequence.new(PAL.accent2, PAL.accent), 0, NumberSequence.new({
        NumberSequenceKeypoint.new(0, 1),
        NumberSequenceKeypoint.new(0.5, 0.1),
        NumberSequenceKeypoint.new(1, 1),
    }))
    State.sweep = sweep

    -- ---- 折叠态胶囊（整颗可点，点任意处展开）----
    local mini = mk("TextButton", {
        Name = "Mini",
        AnchorPoint = Vector2.new(0, 0),
        Position = UDim2.fromOffset(0, 0),
        Size = UDim2.fromOffset(WCOL, HCOL),
        BackgroundTransparency = 1,
        Text = "",
        AutoButtonColor = false,
        Visible = true,
        ZIndex = 9,
    }, panel)
    State.mini = mini

    -- 胶囊内部按 WCOL 摊开：紧凑档 250 / 标准 268 / 宽屏 296，避免宽屏时右侧留一大片空白
    -- 桌面把标题/徽标区间收窄，给右边的尺寸文本留 ~110px：
    -- 「0.050 × 0.050 × 0.050」约 105px，84px 会被截成「0.050 × 0.0…」
    local MTX  = mob and 22 or 26
    local MTW  = mob and 62 or 56
    local MBDX = MTX + MTW + 4
    local MBDW = 22
    local MSZW = WCOL - (mob and 34 or 42) - (MBDX + MBDW + 8)

    local mhover = mk("Frame", {
        Size = UDim2.new(1, 0, 1, 0),
        BackgroundColor3 = Color3.new(1, 1, 1),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ZIndex = 1,
    }, mini)
    State.miniHover = mhover
    mini.MouseEnter:Connect(function()
        if mobile() then return end
        tw(mhover, { BackgroundTransparency = 0.96 }, EASE_SOFT)
    end)
    mini.MouseLeave:Connect(function()
        tw(mhover, { BackgroundTransparency = 1 }, EASE_SOFT)
    end)
    mini.MouseButton1Click:Connect(function()
        State.userCollapsed = false
        setExpanded(true)
    end)

    local mmark = mk("Frame", {
        Size = UDim2.fromOffset(7, 7),
        Position = UDim2.fromOffset(mob and 12 or 14, math.floor((HCOL - 7) / 2)),
        BackgroundColor3 = PAL.accent2,
        BackgroundTransparency = 0.25,
        BorderSizePixel = 0,
        ZIndex = 9,
    }, mini)
    corner(mmark, 3.5)
    State.markDotMini = mmark

    mk("TextLabel", {
        Size = UDim2.fromOffset(MTW, HCOL),
        Position = UDim2.fromOffset(MTX, 0),
        BackgroundTransparency = 1,
        Text = "TINY RULER",
        Font = Enum.Font.GothamBold,
        TextSize = mob and 10 or 9,
        TextColor3 = PAL.text,
        TextXAlignment = Enum.TextXAlignment.Left,
        ZIndex = 9,
    }, mini)

    local mbadge = mk("TextLabel", {
        Size = UDim2.fromOffset(MBDW, mob and 12 or 13),
        Position = UDim2.fromOffset(MBDX, math.floor((HCOL - (mob and 12 or 13)) / 2)),
        BackgroundColor3 = Color3.new(1, 1, 1),
        BackgroundTransparency = 0.92,
        BorderSizePixel = 0,
        Text = "v" .. VERSION,
        Font = Enum.Font.GothamBold,
        TextSize = 8,
        TextColor3 = PAL.sub,
        ZIndex = 9,
    }, mini)
    corner(mbadge, 5)

    local msize = mk("TextLabel", {
        AnchorPoint = Vector2.new(1, 0),
        Position = UDim2.new(1, mob and -34 or -42, 0, 0),
        Size = UDim2.fromOffset(MSZW, HCOL),
        BackgroundTransparency = 1,
        Text = "未选择",
        Font = Enum.Font.Gotham,
        TextSize = mob and 9 or 10,
        TextColor3 = PAL.sub,
        TextXAlignment = Enum.TextXAlignment.Right,
        TextTruncate = Enum.TextTruncate.AtEnd,
        ZIndex = 9,
    }, mini)
    State.miniSize = msize

    local miniChev = makeChevron(mini, WCOL - (mob and 32 or 38), math.floor((HCOL - (mob and 20 or 24)) / 2), mob and 20 or 24)
    State.miniChev = miniChev

    -- ---- Toast（挂在 Root 下，跟随面板底部）----
    local toastW = mob and (WCOL + 12) or 272
    local toastH = 32
    local tframe = mk("Frame", {
        Name = "Toast",
        AnchorPoint = Vector2.new(0.5, 0),
        Position = UDim2.new(0.5, 0, 1, 10),
        Size = UDim2.fromOffset(toastW, toastH),
        BackgroundColor3 = Color3.fromRGB(11, 14, 18),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        Visible = false,
        Active = false,
        ZIndex = 20,
    }, root)
    corner(tframe, 16)
    State.toastStroke = stroke(tframe, Color3.new(1, 1, 1), 1, 1)

    local tdot = mk("Frame", {
        Size = UDim2.fromOffset(5, 5),
        Position = UDim2.fromOffset(14, math.floor((toastH - 5) / 2)),
        BackgroundColor3 = PAL.accent,
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ZIndex = 20,
    }, tframe)
    corner(tdot, 2.5)
    State.toastDot = tdot

    local tlabel = mk("TextLabel", {
        Size = UDim2.new(1, -30, 1, 0),
        Position = UDim2.fromOffset(26, 0),
        BackgroundTransparency = 1,
        Text = "",
        Font = Enum.Font.Gotham,
        TextSize = 11,
        TextColor3 = PAL.text,
        TextTransparency = 1,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd,
        ZIndex = 20,
    }, tframe)
    State.toastLabel = tlabel
    State.toastFrame = tframe

    -- ---- 交互 ----
    headChev.btn.MouseButton1Click:Connect(function()
        State.userCollapsed = State.expanded
        setExpanded(not State.expanded)
    end)
    miniChev.btn.MouseButton1Click:Connect(function()
        State.userCollapsed = false
        setExpanded(true)
    end)

    -- 初始两个箭头都是「向下」：表示可展开
    setChevronState(headChev, false, false)
    setChevronState(miniChev, false, false)
    updateUiScale()
    State.buildOk = true
end

-- 展开 / 折叠：只动 Root 尺寸，Dock 管位置，Body 管抖动，互不抢 Tween
setExpanded = function(exp)
    if State.expanded == exp then return end
    State.expanded = exp
    local m = State.metrics
    if not m then return end
    if exp then
        if State.mini then State.mini.Visible = false end
        if State.body then State.body.Visible = true end
    end
    if State.root then
        local h = exp and (State.customOpen and m.hexpcus or m.hexp) or m.hcol
        tw(State.root, { Size = UDim2.fromOffset(exp and m.W or m.wcol, h) },
            TweenInfo.new(0.44, Enum.EasingStyle.Quart, Enum.EasingDirection.Out))
    end
    setChevronState(State.headChev, exp, true)
    setChevronState(State.miniChev, exp, true)
    State.expandToken = (State.expandToken or 0) + 1
    local token = State.expandToken
    if not exp then
        task.delay(0.24, function()
            if State.expandToken ~= token or State.expanded then return end
            if State.body then State.body.Visible = false end
            if State.mini then State.mini.Visible = true end
        end)
    end
end

setCustomOpen = function(open)
    if not State.isMobile then return end
    if not State.customRow then return end
    if State.customOpen == open then return end
    State.customOpen = open
    State.customRow.Visible = open
    local m = State.metrics
    if State.actionRow then
        tw(State.actionRow, { Position = UDim2.fromOffset(m.pad, open and m.actY2 or m.actY) },
            TweenInfo.new(0.3, Enum.EasingStyle.Quart, Enum.EasingDirection.Out))
    end
    if State.expanded and State.root then
        tw(State.root, { Size = UDim2.fromOffset(m.W, open and m.hexpcus or m.hexp) },
            TweenInfo.new(0.3, Enum.EasingStyle.Quart, Enum.EasingDirection.Out))
    end
end

setStepUI = function(value, custom)
    if not State.stepChips then return end
    local customIdx = State.customIdx or #State.stepChips
    local idx = customIdx
    if not custom then
        for i, c in ipairs(State.stepChips) do
            if c.value ~= nil and math.abs(c.value - (value or 0)) < 1e-9 then
                idx = i
                break
            end
        end
    end
    local chip = State.stepChips[idx]
    if chip and State.stepThumb then
        local w = State.chipW or 52
        local h = State.thumbH or 22
        -- 先撑宽 5px 再回弹：滑动时有轻微的「拉伸-吸附」手感
        State.stepThumb.Size = UDim2.fromOffset(w + 5, h)
        tw(State.stepThumb, {
            Position = UDim2.fromOffset(chip.btn.Position.X.Offset, 3),
            Size = UDim2.fromOffset(w, h),
        }, TweenInfo.new(0.3, Enum.EasingStyle.Quint, Enum.EasingDirection.Out))
    end
    for i, c in ipairs(State.stepChips) do
        tw(c.btn, { TextColor3 = (i == idx) and PAL.text or PAL.sub }, EASE_SOFT)
    end
    if State.customStroke then
        local on = (idx == customIdx)
        tw(State.customStroke, {
            Color = on and PAL.accent or Color3.new(1, 1, 1),
            Transparency = on and 0.35 or 0.88,
        }, EASE_SOFT)
    end
end

applyActionMode = function(mode)
    if not State.actionBtn then return end
    local lbl = State.actionLabel
    local layer = State.actionAccent
    if mode == "ready" then
        if layer then tw(layer, { BackgroundTransparency = 0 }, EASE_SNAP) end
        if lbl then
            lbl.Text = "开始缩放 · 出现手柄"
            tw(lbl, { TextColor3 = Color3.new(1, 1, 1) }, EASE_SNAP)
        end
        State.actionBtn.Selectable = true
    elseif mode == "drag" then
        if layer then tw(layer, { BackgroundTransparency = 1 }, EASE_SNAP) end
        if lbl then
            lbl.Text = "拖动青色手柄 · 松手自动提交"
            tw(lbl, { TextColor3 = PAL.sub }, EASE_SNAP)
        end
        State.actionBtn.Selectable = false
    else
        if layer then tw(layer, { BackgroundTransparency = 1 }, EASE_SNAP) end
        if lbl then
            lbl.Text = "点选一个方块"
            tw(lbl, { TextColor3 = PAL.faint }, EASE_SNAP)
        end
        State.actionBtn.Selectable = false
    end
end

playEntrance = function()
    local m = State.metrics
    if not (State.dock and m) then return end
    -- 取消还没跑完的退场，避免「刚重新装备就被上一轮延迟关掉」
    State.exitToken = (State.exitToken or 0) + 1
    -- 从左边缘滑出：Dock 整层先左移，再回位
    State.dock.Position = UDim2.new(0, -26, 0, 0)
    tw(State.dock, { Position = UDim2.new(0, 0, 0, 0) },
        TweenInfo.new(0.54, Enum.EasingStyle.Quint, Enum.EasingDirection.Out))
    if State.panelFrame then
        State.panelFrame.BackgroundTransparency = 1
        tw(State.panelFrame, { BackgroundTransparency = 0.05 }, TweenInfo.new(0.32, Enum.EasingStyle.Sine))
    end
    if State.seam then
        State.seam.BackgroundTransparency = 1
        tw(State.seam, { BackgroundTransparency = 0.55 }, TweenInfo.new(0.5, Enum.EasingStyle.Sine))
    end
    if State.lseam then
        State.lseam.BackgroundTransparency = 1
        tw(State.lseam, { BackgroundTransparency = 0.55 }, TweenInfo.new(0.62, Enum.EasingStyle.Sine))
    end
end

-- 卸下工具时的退场：整块沿左边缘收回去（Quint In = 先顿一下再加速滑出）
playExit = function()
    local m = State.metrics
    if not State.gui then return end
    if not (State.dock and State.gui.Enabled) then
        State.gui.Enabled = false
        return
    end
    State.exitToken = (State.exitToken or 0) + 1
    local token = State.exitToken
    local dist = ((m and m.W) or 360) + 48
    State.dock.Position = UDim2.new(0, 0, 0, 0)
    tw(State.dock, { Position = UDim2.new(0, -dist, 0, 0) },
        TweenInfo.new(0.38, Enum.EasingStyle.Sine, Enum.EasingDirection.Out))
    task.delay(0.40, function()
        if State.exitToken ~= token then return end
        if State.gui then State.gui.Enabled = false end
        -- 归位，下次装备时入场动画从上一次的位置继续
        if State.dock then State.dock.Position = UDim2.new(0, -26, 0, 0) end
    end)
end

local function shakeBody()
    if not State.body then return end
    State.shakeToken = (State.shakeToken or 0) + 1
    local token = State.shakeToken
    task.spawn(function()
        local seq = { 6, -5, 4, -3, 2, 0 }
        for _, dx in ipairs(seq) do
            if State.shakeToken ~= token or not State.body then return end
            tw(State.body, { Position = UDim2.new(0, dx, 0, 0) }, TweenInfo.new(0.06, Enum.EasingStyle.Linear))
            task.wait(0.06)
        end
    end)
end

uiFlashLock = function(reason)
    local kind = "zone"
    if reason and string.find(reason, "库存") then
        kind = "inv"
    elseif reason and (string.find(reason, "任务") or string.find(reason, "挑战")) then
        kind = "quest"
    end
    local chip = State.lockChips and State.lockChips[kind]
    if chip then
        chip.dot.BackgroundColor3 = PAL.danger
        chip.dot.BackgroundTransparency = 0
        chip.label.TextColor3 = PAL.danger
        task.delay(0.95, function()
            if chip.dot.Parent then
                chip.dot.BackgroundColor3 = PAL.faint
                chip.dot.BackgroundTransparency = 0.25
                chip.label.TextColor3 = PAL.faint
            end
        end)
    end
    shakeBody()
end

uiFlashSuccess = function()
    if State.sweep then
        local s = State.sweep
        s.Position = UDim2.new(0, -140, 0, 0)
        s.BackgroundTransparency = 0.2
        s.Visible = true
        tw(s, { Position = UDim2.new(0, State.metrics.W, 0, 0), BackgroundTransparency = 1 },
            TweenInfo.new(0.55, Enum.EasingStyle.Quint, Enum.EasingDirection.Out))
    end
    for _, lbl in pairs(State.axisValueLabels or {}) do
        lbl.TextColor3 = PAL.ok
        task.delay(0.46, function()
            if lbl.Parent then lbl.TextColor3 = PAL.text end
        end)
    end
    for _, chip in pairs(State.lockChips or {}) do
        chip.dot.BackgroundColor3 = PAL.ok
        chip.dot.BackgroundTransparency = 0
        chip.label.TextColor3 = PAL.ok
        task.delay(0.85, function()
            if chip.dot.Parent then
                chip.dot.BackgroundColor3 = PAL.faint
                chip.dot.BackgroundTransparency = 0.25
                chip.label.TextColor3 = PAL.faint
            end
        end)
    end
end

-- ------------------------- 界面数据刷新 -------------------------

local invCache = { model = nil, at = -1, left = nil }

updateGui = function()
    if not State.gui then return end
    local pp = State.selPart
    if not (pp and pp.Parent) then
        pp = selPart()
    end
    local model = pp and pp.Parent or nil
    if not pp and State.hovered then
        pp = primaryPart(State.hovered)
        model = State.hovered
    end

    if pp and pp.Parent and pp:IsA("BasePart") then
        local cur = State.previewSize or pp.Size
        if State.targetModel ~= model then
            State.targetModel = model
            if State.nameLabel then
                State.nameLabel.Text = (model and model.Name) or "方块"
            end
            State.iconModel = model
            refreshIcon(State.iconFrame, model)
        end
        State.targetSize = cur

        local unit = unitVolumeFor(model.Name)
        local owned = ownedCountFor(model.Name)
        if unit and owned and unit > 0 then
            local now = os.clock()
            if invCache.model ~= model or now - invCache.at > 0.25 then
                invCache.model = model
                invCache.at = now
                invCache.left = math.floor(owned - (usedUnitsFor(model.Name, unit, model, cur) or 0))
            end
            local left = invCache.left or 0
            if left < 0 then left = 0 end
            State.targetLeft = left
            State.targetCost = math.max(cur.X * cur.Y * cur.Z / unit, 1)
        else
            State.targetLeft = nil
            State.targetCost = nil
        end
    else
        if State.targetModel ~= nil then
            State.targetModel = nil
            if State.nameLabel then State.nameLabel.Text = "点击方块开始" end
            State.iconModel = nil
            refreshIcon(State.iconFrame, nil)
        end
        State.targetSize = nil
        State.targetLeft = nil
        State.targetCost = nil
    end

    if State.equipped and mobile() and not State.placeConnected and connectPlace then
        connectPlace()
    end
end

-- ------------------------- 每帧视觉推进 -------------------------

tickGui = function(dt)
    if not (State.gui and State.gui.Enabled) then return end
    State.clock = (State.clock or 0) + dt
    local now = os.clock()
    local live = State.dragStart ~= nil

    -- 品牌点呼吸
    local pulse = 0.3 + 0.14 * math.sin(State.clock * 2.2)
    if State.markDot then State.markDot.BackgroundTransparency = pulse end
    if State.markDotMini then State.markDotMini.BackgroundTransparency = pulse end

    local pp = State.selPart
    if not (pp and pp.Parent) then
        pp = selPart()
    end
    local hasSel = (pp ~= nil and pp.Parent ~= nil)

    -- 首次选中自动展开（手机端胶囊 → 面板）
    if hasSel and not State.expanded and not State.userCollapsed and not State.autoExpanded then
        State.autoExpanded = true
        setExpanded(true)
    end

    -- 状态胶囊
    local st, stc
    if State.deniedAt and (now - State.deniedAt) < 1.0 then
        st, stc = "受限", PAL.danger
    elseif live then
        st, stc = "调节中", PAL.accent
    elseif hasSel then
        st, stc = "就绪", PAL.ok
    else
        st, stc = "待选", PAL.faint
    end
    if State.statusLabel and State.statusLabel.Text ~= st then
        State.statusLabel.Text = st
        tw(State.statusLabel, { TextColor3 = stc }, EASE_SOFT)
    end

    -- 三轴数值滚动 + 条宽
    local tgt = State.targetSize
    local tv = { x = 0, y = 0, z = 0 }
    if tgt then
        tv.x, tv.y, tv.z = tgt.X, tgt.Y, tgt.Z
    end
    local maxV = math.max(tv.x, tv.y, tv.z, 0.001)
    local speed = live and 26 or 16
    for _, ax in ipairs(AXIS_ORDER) do
        local cur = State.viz[ax] or 0
        local t = tv[ax]
        cur = cur + (t - cur) * (1 - math.exp(-speed * dt))
        if math.abs(cur - t) < 0.0005 then cur = t end
        State.viz[ax] = cur
        local val = State.axisValueLabels[ax]
        if val then
            local txt = tgt and string.format("%.3f", cur) or "—"
            if val.Text ~= txt then val.Text = txt end
        end
        local fill = State.axisFills[ax]
        if fill then
            local pct = tgt and math.clamp(cur / maxV, 0, 1) or 0
            local w = math.floor(pct * State.barW)
            if tgt and cur > 0 and w < 3 then w = 3 end
            fill.Size = UDim2.fromOffset(w, State.barH)
        end
    end

    -- 拖动轴高亮
    local actAxis = live and State.previewAxis or nil
    if actAxis ~= State.activeAxis then
        State.activeAxis = actAxis
        for _, ax in ipairs(AXIS_ORDER) do
            local fill = State.axisFills[ax]
            if fill then
                tw(fill, { BackgroundTransparency = (actAxis == nil or actAxis == string.upper(ax)) and 0.2 or 0.55 }, EASE_SOFT)
            end
        end
    end

    -- 图标 3D 转台
    if State.iconCam and State.expanded then
        State.iconAngle = (State.iconAngle or 0) + dt * (live and 1.0 or 0.22)
        local r = State.iconRadius or 6
        State.iconCam.CFrame = CFrame.lookAt(
            Vector3.new(math.cos(State.iconAngle) * r, State.iconLift or 0, math.sin(State.iconAngle) * r),
            Vector3.new(0, 0, 0)
        )
    end

    -- 库存 / 消耗
    if State.stockValue then
        local txt = State.targetLeft and tostring(State.targetLeft) or "—"
        if State.stockValue.Text ~= txt then State.stockValue.Text = txt end
    end
    if State.costValue then
        local txt = "—"
        if State.targetCost then
            local c = State.targetCost
            txt = (c >= 10) and string.format("%.0f", c) or string.format("%.2f", c)
        end
        if State.costValue.Text ~= txt then State.costValue.Text = txt end
    end
    if State.mobileStat then
        local a = State.targetLeft and tostring(State.targetLeft) or "—"
        local b = "—"
        if State.targetCost then
            local c = State.targetCost
            b = (c >= 10) and string.format("%.0f", c) or string.format("%.2f", c)
        end
        local txt = "库存 " .. a .. " · 本次 " .. b
        if State.mobileStat.Text ~= txt then State.mobileStat.Text = txt end
    end

    -- 胶囊尺寸
    if State.miniSize then
        local txt = tgt and (fmtBrief(tgt.X) .. " × " .. fmtBrief(tgt.Y) .. " × " .. fmtBrief(tgt.Z)) or "未选择"
        if State.miniSize.Text ~= txt then State.miniSize.Text = txt end
    end

    -- 拖动时的光缝/描边
    if State.liveVisual ~= live then
        State.liveVisual = live
        if State.seam then
            tw(State.seam, { BackgroundTransparency = live and 0.15 or 0.55 }, EASE_SOFT)
        end
        if State.lseam then
            tw(State.lseam, { BackgroundTransparency = live and 0.2 or 0.55 }, EASE_SOFT)
        end
        if State.panelStroke then
            tw(State.panelStroke, {
                Transparency = live and 0.45 or 0.82,
                Color = live and PAL.accent or Color3.new(1, 1, 1),
            }, EASE_SOFT)
        end
    end

    -- 手机端 CTA
    if State.actionBtn then
        local mode
        local handlesOnSel = State.handles ~= nil and pp ~= nil and State.handles.Adornee == pp
        if hasSel and not handlesOnSel then
            mode = "ready"
        elseif hasSel then
            mode = "drag"
        else
            mode = "idle"
        end
        if mode ~= State.actionMode then
            State.actionMode = mode
            applyActionMode(mode)
        end
        if State.actionGlow then
            local base = (mode == "ready") and (0.9 + 0.06 * math.sin(State.clock * 2.6)) or 1
            State.actionGlow.BackgroundTransparency = base
        end
    end

    -- PC 提示语
    if State.hintLabel then
        local txt
        if hasSel then
            txt = live and "松开即提交" or "拖动青色手柄"
        else
            txt = "点选方块开始"
        end
        if State.hintLabel.Text ~= txt then State.hintLabel.Text = txt end
    end

    -- RF 指示灯
    if State.rfDot then
        local ok = State.rf and State.rf.Parent ~= nil
        local col = ok and PAL.ok or PAL.warn
        if State.rfDot.BackgroundColor3 ~= col then
            State.rfDot.BackgroundColor3 = col
        end
    end
end

-- ------------------------- 相机锁 -------------------------

local function lockCamera()
    local cam = workspace.CurrentCamera
    if not cam then return end
    -- 不能用 State.camLocked 早退：它可能和真实相机状态不同步（比如重生/换相机后
    -- CameraType 已经被 Roblox 重置回 Custom），那样就变成「以为锁着、其实没锁」
    if State.camLocked and State.camBindCam == cam and cam.CameraType == Enum.CameraType.Scriptable then
        return
    end
    local subject = cam.CameraSubject
    if subject and subject:IsA("Humanoid") then
        subject = subject.RootPart
    end
    if not (subject and subject:IsA("BasePart") and subject.Parent) then
        toast("视角锁：找不到角色 RootPart", 2, "warn")
        return
    end
    State.camLocked = true
    State.camBindCam = cam
    State.camSubject = subject
    State.camSavedCam = cam.CFrame
    State.camSavedPos = subject.Position
    cam.CameraType = Enum.CameraType.Scriptable
    local fn = function()
        -- 每帧现取相机：转屏/重生后 CurrentCamera 会换成新对象，闭包里存着的旧 cam 会失效
        local c = workspace.CurrentCamera
        local s = State.camSubject
        if not (c and s and s.Parent) then return end
        if c ~= State.camBindCam then
            -- 相机对象换了：以当前相机为基准重新锚定，别把视角弹回去
            State.camBindCam = c
            State.camSavedCam = c.CFrame
            State.camSavedPos = s.Position
            return
        end
        c.CFrame = State.camSavedCam + (s.Position - State.camSavedPos)
    end
    State.camBindFn = fn
    RunService:UnbindFromRenderStep(CAM_BIND)
    RunService:BindToRenderStep(CAM_BIND, Enum.RenderPriority.Camera.Value + 1, fn)
    print("[TinyRuler] 视角锁已启用 · subject=" .. subject:GetFullName() .. " · cam=" .. cam:GetFullName())
end

local function unlockCamera()
    -- 幂等：即使 State.camLocked 已不同步也要解绑，否则会一直抢着写相机
    RunService:UnbindFromRenderStep(CAM_BIND)
    State.camLocked = false
    State.camSubject = nil
    local cam = workspace.CurrentCamera
    if cam and cam.CameraType == Enum.CameraType.Scriptable then
        cam.CameraType = Enum.CameraType.Custom
    end
end

-- ------------------------- 选择框 / 手柄 -------------------------

local function ensureSelection()
    if State.selection then return State.selection end
    local sb = Instance.new("SelectionBox")
    sb.Name = "TinyRulerSB"
    sb.Color3 = SELECT_COLOR
    sb.SurfaceColor3 = SELECT_SURFACE
    sb.SurfaceTransparency = 0.5
    sb.LineThickness = 0.01
    sb.Parent = workspace
    State.selection = sb
    return sb
end

local function setHover(model)
    if State.hovered == model then return end
    State.hovered = model
    local sb = ensureSelection()
    if not sb then return end
    if model then
        local pp = primaryPart(model)
        if pp then
            local s = pp.Size
            sb.Adornee = model
            sb.LineThickness = math.max(0.01, math.min(s.X, s.Y, s.Z, 2) / 13.334)
        else
            sb.Adornee = nil
        end
    else
        sb.Adornee = nil
    end
    updateGui()
end

-- ------------------------- 手机端流程（照原版） -------------------------

local function tabletGui()
    local pg = LP:FindFirstChild("PlayerGui")
    return pg and pg:FindFirstChild("TabletToolGui") or nil
end

local function tabletFrame()
    local gui = tabletGui()
    return gui and gui:FindFirstChild("Frame") or nil
end

local function showTabletPlace(show)
    local frame = tabletFrame()
    if not frame then return end
    -- 只控制面板显隐，不碰 Turn/Rotate/SpeedBuildingToggle 的可见性：
    -- 那些是 BuildingTool 等共用的按钮，动它们会让其他工具失效
    frame.Visible = show
end

connectPlace = function()
    if State.placeConnected then return end
    local frame = tabletFrame()
    local place = frame and frame:FindFirstChild("Place", true)
    if not place then return end
    State.placeConnected = true
    -- 只在装备着卷尺时才接管 Place：其他工具（BuildingTool 等）也用它放方块，不能抢
    State.placeConn = place.MouseButton1Down:Connect(function()
        if not State.equipped then return end
        local char = LP.Character
        if not (char and State.tool and State.tool.Parent == char) then return end
        showTabletPlace(false)
        if startScaleMode then startScaleMode() end
    end)
end

local function clearHandles()
    if State.handles then
        pcall(function() State.handles:Destroy() end)
        State.handles = nil
    end
    State.selPart = nil
    State.dragStart = nil
    unlockCamera()
end

local function reequipTool()
    local char = LP.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    local tool = State.tool
    if not (hum and tool) then return false end
    pcall(function() hum:UnequipTools() end)
    task.wait(0.2)
    pcall(function() hum:EquipTool(tool) end)
    task.wait(0.35)
    local r = tool:FindFirstChild("RF")
    if r then State.rf = r end
    return tool.Parent == char
end

local function nowMs()
    return DateTime.now().UnixTimestampMillis
end

local function nearAxis(a, b)
    return math.abs(a - b) <= math.max(0.002, math.min(a, b) * 0.05)
end

local function sizeClose(a, b)
    return nearAxis(a.X, b.X) and nearAxis(a.Y, b.Y) and nearAxis(a.Z, b.Z)
end

local function commitInner(pp)
    if not pp or not pp.Parent then return end
    local start = State.dragStart
    State.dragStart = nil -- 先清空，防止 MouseButton1Up 与 InputEnded 重复提交
    local model = pp.Parent
    -- 每次提交都从玩家身上实时取当前那把卷尺的 RF（避免用背包里过期的那份）
    local char = LP.Character
    local liveTool = char and char:FindFirstChild("ScalingTool")
    local rf = (liveTool and liveTool:FindFirstChild("RF")) or State.rf
    if not rf then
        toast("找不到 RF（ScalingTool 状态异常）", 2.5, "warn")
        return
    end
    -- 目标尺寸/位置来自拖动记录（预览已实时写进方块，这里取拖动结果）
    local size = State.previewSize or pp.Size
    -- 用拖动后的位置提交，和手柄保持「对面固定」的效果一致
    local cf = State.previewCF or (start and start.cf) or pp.CFrame
    State.previewSize = nil
    State.previewCF = nil

    -- 没变化就不发（服务端会判无效）
    if start and (size - start.size).Magnitude < 1e-5 then
        return
    end

    -- 发送前把本地尺寸还原，否则回读会立刻命中预览值、误判成功。
    -- 只还原尺寸、位置保持拖动后的位置，这样回弹幅度最小（只闪一下尺寸）。
    if start then
        pp.Size = start.size
    end

    -- 实测：服务端会真正应用尺寸，但返回值经常是 nil。
    -- 所以不能靠返回值判断成功，必须像面板工具那样回读方块尺寸。
    local ok, resSize, resCF = pcall(function()
        return rf:InvokeServer(model, size, cf)
    end)

    local t0 = nowMs()
    repeat
        task.wait(0.03)
    until sizeClose(pp.Size, size) or (nowMs() - t0) > 1200
    local applied = sizeClose(pp.Size, size)

    print(string.format("[TinyRuler] 提交 %s · size=(%.4f,%.4f,%.4f) · ok=%s · applied=%s · 实际=(%.4f,%.4f,%.4f) · ret=(%s, %s)",
        tostring(model.Name), size.X, size.Y, size.Z, tostring(ok), tostring(applied),
        pp.Size.X, pp.Size.Y, pp.Size.Z, tostring(resSize), tostring(resCF)))

    if applied then
        if ok and typeof(resSize) == "Vector3" then
            pp.Size = resSize
        end
        if ok and typeof(resCF) == "CFrame" then
            pp.CFrame = resCF
        else
            pp.CFrame = cf
        end
        toast("尺寸已生效", 2, "ok")
        if uiFlashSuccess then uiFlashSuccess() end
    else
        if start then
            pp.Size = start.size
            pp.CFrame = start.cf
        end
        local why
        if not ok then
            why = "服务端报错：" .. tostring(resSize)
        else
            why = "服务端未生效（尺寸没变化）"
        end
        if #why > 56 then why = string.sub(why, 1, 56) .. "…" end
        toast(why, 3, "warn")
    end
    updateGui()
end

-- 提交期间（含 InvokeServer 与最长 1.2 秒回读）挂 committing，
-- 渲染步的重建判据会跳过，避免「先重排面板、提示才出来」的观感问题。
local function commit(pp)
    if State.committing then return end
    State.committing = true
    local okc, err = pcall(commitInner, pp)
    State.committing = false
    if not okc then
        warn("[TinyRuler] 提交异常：" .. tostring(err))
    end
end

-- 手机端不再自定义触摸拖动：进入缩放模式后，手柄由引擎 Handles 处理（原版就是触摸拖 Handles）
local AXIS_OF = {
    [Enum.NormalId.Right] = { axis = "X", dir = 1 },
    [Enum.NormalId.Left] = { axis = "X", dir = -1 },
    [Enum.NormalId.Top] = { axis = "Y", dir = 1 },
    [Enum.NormalId.Bottom] = { axis = "Y", dir = -1 },
    [Enum.NormalId.Back] = { axis = "Z", dir = 1 },
    [Enum.NormalId.Front] = { axis = "Z", dir = -1 },
}

-- 真正创建引擎 Handles（PC 端选中即建；手机端等玩家点「开始缩放」再调）
local function createHandles(pp)
    if State.handles then
        pcall(function()
            State.handles:Destroy()
        end)
        State.handles = nil
    end

    local h = Instance.new("Handles")
    h.Adornee = pp
    h.Style = Enum.HandlesStyle.Resize
    h.Color3 = HANDLE_COLOR
    h.Parent = LP.PlayerGui
    State.handles = h

    local sb = ensureSelection()
    if sb then sb.Adornee = nil end

    h.MouseButton1Down:Connect(function()
        local part = h.Adornee
        if not part or not part.Parent then return end
        -- 手机端：拖动前确保相机锁着（startScaleMode 里锁过一次，这里防重复）
        if mobile() then lockCamera() end
        State.dragStart = { size = part.Size, cf = part.CFrame }
        updateGui()
    end)

    h.MouseDrag:Connect(function(normalId, delta)
        local def = AXIS_OF[normalId]
        local part = h.Adornee
        if not def or not part or not part.Parent then return end
        -- 手机端兜底：有些触摸拖动只来 MouseDrag、不来 MouseButton1Down，这里补一次锁
        if mobile() and not State.camLocked then lockCamera() end
        local start = State.dragStart
        if not start then
            State.dragStart = { size = part.Size, cf = part.CFrame }
            start = State.dragStart
        end

        if State.step and State.step > 0 then
            -- Handles 的 delta 是从按下到现在的累计值；用四舍五入取整到最近步长，
            -- 不能用 `delta - delta % step`（负数 + 浮点误差会被压到下一个更大的整步，直接跌到下限）
            delta = math.floor(delta / State.step + 0.5) * State.step
        end

        local oldAxis = getAxis(start.size, def.axis)
        local val = math.max(oldAxis + delta, MIN_SIZE)
        local newSize = withAxis(start.size, def.axis, val)
        local offset = (val - oldAxis) / 2 * def.dir
        local newCF = start.cf * axisCFrame(def.axis, offset)

        -- 原版同样的三重锁：超出建造区域 / 库存不足 / 挑战限制。锁住时停在上一次合法状态。
        local deny = checkDeny(part.Parent, start.size, newSize, newCF)
        if deny then
            denyFeedback(deny)
            return
        end

        -- 实时预览：直接改方块本地属性（与原版工具一致，拖动时就能看到变化）
        part.Size = newSize
        part.CFrame = newCF
        State.previewSize = newSize
        State.previewCF = newCF
        State.previewAxis = def.axis
        updateGui()
    end)

    h.MouseButton1Up:Connect(function()
        local part = h.Adornee
        if State.dragStart and part and part.Parent then
            commit(part)
        end
        State.dragStart = nil
        unlockCamera()
        updateGui()
    end)
end

local function ensureHandles(model)
    local pp = primaryPart(model)
    if not pp then return end

    -- 手机/平板：触摸只负责选中，不建手柄（和原版一样，原版也要先点 TabletToolGui 的 Place）
    if mobile() then
        if State.handles and State.handles.Adornee == pp then
            -- 手柄已经在这块上：只保证面板可见，不动手柄
            State.selPart = pp
            showTabletPlace(true)
            updateGui()
            return
        end
        if State.handles then
            -- 手柄在别的方块上：只换选中/描边，旧手柄留着，等玩家点「开始缩放」再切换（原版行为）
            State.selPart = pp
            local sb = ensureSelection()
            if sb then
                sb.Adornee = model
                local s = pp.Size
                sb.LineThickness = math.max(0.01, math.min(s.X, s.Y, s.Z, 2) / 13.334)
            end
            setHover(model)
            showTabletPlace(true)
            updateGui()
            return
        end
        State.selPart = pp
        local sb = ensureSelection()
        if sb then
            sb.Adornee = model
            local s = pp.Size
            sb.LineThickness = math.max(0.01, math.min(s.X, s.Y, s.Z, 2) / 13.334)
        end
        setHover(model)
        showTabletPlace(true)
        updateGui()
        return
    end

    if State.handles and State.handles.Adornee == pp then
        return
    end
    -- 电脑端：点另一个方块直接把手柄切过去（原版 PC 没有「再点一次确认」这一步）
    clearHandles()
    createHandles(pp)
    setHover(model)
end

-- 手机端「开始缩放」：等价于原版 TabletToolGui 的 Place 按钮——出现手柄。
-- 相机不在这里锁：只在真正按住手柄拖动时锁（见 createHandles 的 MouseButton1Down/MouseDrag），
-- 松手即解锁，选中方块后仍可自由转视角。
startScaleMode = function()
    -- 优先用「刚选中的方块」：手柄在 A、又点了 B 时，点 Place 是把 B 的手柄建出来（切换过去）
    local pp = State.selPart
    if not (pp and pp.Parent and pp:IsA("BasePart")) then
        pp = selPart()
    end
    if not (pp and pp.Parent) then
        toast("先点一下方块选中", 2, "warn")
        return
    end
    showTabletPlace(false)
    createHandles(pp)
    toast("已进入缩放模式 · 拖动青色手柄", 2, "accent")
    updateGui()
end

-- ------------------------- 悬停跟踪 -------------------------

local function refreshHover()
    if not State.equipped then return end
    if State.touchMode then
        -- 触摸设备没有鼠标悬停：选中后让选择框跟随当前方块；出手柄后不再描边（原版同款）
        local pp = State.selPart
        if not (pp and pp.Parent) then
            pp = selPart()
        end
        if pp and pp.Parent then
            local sb = ensureSelection()
            if sb then
                if State.handles then
                    sb.Adornee = nil
                else
                    sb.Adornee = pp.Parent
                    local s = pp.Size
                    sb.LineThickness = math.max(0.01, math.min(s.X, s.Y, s.Z, 2) / 13.334)
                end
            end
            State.hovered = pp.Parent
        end
        return
    end
    local target = mouse.Target
    local model = resolveModel(target)
    if State.handles and State.handles.Adornee and State.handles.Adornee.Parent then
        local hm = State.handles.Adornee.Parent
        if model == hm then
            local sb = ensureSelection()
            if sb then sb.Adornee = nil end
            State.hovered = hm
            return
        end
    end
    setHover(model)
end

-- ------------------------- 工具绑定 -------------------------

local function silenceVanilla(tool)
    for _, c in ipairs(tool:GetChildren()) do
        if c:IsA("LocalScript") then
            pcall(function() c.Enabled = false end)
            pcall(function()
                if c.Enabled then c:Destroy() end
            end)
        end
    end
end

-- 构建失败时把引用全清掉，下次装备可以干净重建（也不会留下一个空壳面板）
local function clearUiRefs()
    State.gui, State.dock, State.root, State.body, State.mini = nil, nil, nil, nil, nil
    State.panelFrame, State.panelStroke, State.metrics = nil, nil, nil
    State.headChev, State.miniChev, State.miniSize, State.statusLabel = nil, nil, nil, nil
    State.seam, State.lseam, State.sweep, State.markDot, State.markDotMini = nil, nil, nil, nil, nil
    State.nameLabel, State.iconFrame = nil, nil
    State.toastFrame, State.toastLabel, State.toastDot, State.toastStroke = nil, nil, nil, nil
    -- 名字/图标是按 targetModel 判重的：不清掉的话重建后 updateGui 认为「还是同一块方块」，
    -- 新 nameLabel 停在默认文案、新 iconFrame 空着，iconCam 还指着随旧 GUI 销毁的相机
    State.targetModel, State.iconModel, State.iconCam = nil, nil, nil
    -- UIScale 随旧 GUI 一起销毁：不清掉的话 updateUiScale 每帧还在给死实例写 Scale
    State.uiScale = nil
    State.buildOk = false
end

local function ensureGui()
    -- 必须连 Parent 一起查：PlayerGui 被外部清掉时 gui 引用还在，但界面已经没了，
    -- 只看 gui/buildOk 会让 UI「假活」（toast 全走 print，界面再也不出现）
    if State.gui and State.gui.Parent and State.buildOk then return true end
    if State.gui then
        pcall(function() State.gui:Destroy() end)
    end
    clearUiRefs()
    local ok, err = xpcall(buildGui, debug.traceback)
    if not ok or not State.buildOk then
        if State.gui then pcall(function() State.gui:Destroy() end) end
        clearUiRefs()
        warn("[TinyRuler] 界面构建失败：" .. tostring(err))
        return false
    end
    return true
end

-- 按当前档位重建界面。snap=true 时直接给最终尺寸（不先缩成胶囊再长开）。
-- 注：当前所有调用方都传 true；snap=false 的补间分支仅为调试保留，正常流程走不到。
local function rebuildGui(snap)
    local old = State.gui
    local wasEnabled = old and old.Enabled
    local wasExpanded = State.expanded
    local wasCustomOpen = State.customOpen
    local wasCustomText = State.customBox and State.customBox.Text or nil
    clearUiRefs()
    if old then pcall(function() old:Destroy() end) end
    if not ensureGui() then return false end
    State.gui.Enabled = wasEnabled ~= false
    if wasExpanded then
        if snap then
            State.expanded = true
            if State.mini then State.mini.Visible = false end
            if State.body then State.body.Visible = true end
            local m = State.metrics
            if State.root and m then
                State.root.Size = UDim2.fromOffset(m.W, m.hexp)
            end
            setChevronState(State.headChev, true, false)
            setChevronState(State.miniChev, true, false)
        else
            setExpanded(true)
        end
    end
    if wasCustomOpen and State.isMobile and State.customRow then
        -- 开着「自定」转屏：直接展开输入行，别再走补间
        State.customOpen = true
        State.customRow.Visible = true
        local m = State.metrics
        if State.actionRow and m then
            State.actionRow.Position = UDim2.fromOffset(m.pad, m.actY2)
        end
        if State.expanded and State.root and m then
            State.root.Size = UDim2.fromOffset(m.W, m.hexpcus)
        end
    end
    -- 正在输入的数字不能丢（比如输了半截的 0.037）：
    -- 不跟 customOpen 判断，桌面端重建时同样回填
    if wasCustomText and State.customBox then
        State.customBox.Text = wasCustomText
    end
    if State.stepChips and #State.stepChips > 0 then
        setStepUI(State.step, false)
    end
    updateGui()
    return true
end

local function onEquip()
    State.equipped = true
    -- 转屏/顶栏高度变化在未装备时也会被记下来：先按新档位重建，再播入场动画，
    -- 否则入场白播一次、下一帧界面又瞬变。失败就留着 pendingBand，下一帧再试。
    if State.pendingBand then
        if rebuildGui(true) then
            State.pendingBand = nil
            State.lastRebuildAt = nowMs()
            State.rebuildFails = 0
        else
            State.lastRebuildFailAt = nowMs()
        end
    end
    if not ensureGui() then return end
    State.gui.Enabled = true
    ensureSelection()
    connectPlace()
    showTabletPlace(false)
    State.userCollapsed = false
    State.autoExpanded = false
    if State.toastFrame then State.toastFrame.Visible = false end
    if State.root then
        -- 电脑从胶囊展开；手机先留在胶囊，首次选中自动展开
        setExpanded(not State.isMobile)
    end
    playEntrance()
    refreshHover()
    updateGui()
    if State.stepChips and #State.stepChips > 0 then
        setStepUI(State.step, false)
    end
end

local function onUnequip()
    State.equipped = false
    clearHandles()
    showTabletPlace(false)
    -- 卸下时断开 Place 连接，别影响其他工具
    if State.placeConn then
        pcall(function() State.placeConn:Disconnect() end)
        State.placeConn = nil
    end
    State.placeConnected = false
    if State.selection then
        State.selection.Adornee = nil
    end
    -- 不要瞬间关掉：整块向左滑出再隐藏
    playExit()
    unlockCamera()
end

local function bindTool(tool)
    if State.bound and State.tool == tool then return end
    State.tool = tool
    State.rf = tool:FindFirstChild("RF")
    -- 禁用原版 LocalScript：否则原版的橙色手柄会和我们叠在同一位置，把青色手柄盖住
    silenceVanilla(tool)
    State.bound = true

    State.equipConn = tool.Equipped:Connect(function()
        if State.tool == tool then onEquip() end
    end)
    State.unequipConn = tool.Unequipped:Connect(function()
        if State.tool == tool then onUnequip() end
    end)

    if tool.Parent and tool.Parent:IsA("Model") then
        -- 已经拿在手上
        onEquip()
    end
end

local function findTool()
    local char = LP.Character
    local t = char and char:FindFirstChild("ScalingTool")
    if t then return t end
    local bp = LP:FindFirstChild("Backpack")
    return bp and bp:FindFirstChild("ScalingTool")
end

-- 找到工具就绑定；还没进背包就等它出现（重生 / 刚加载时工具会晚一点恢复）
local function ensureBound()
    local t = findTool()
    if t then
        bindTool(t)
        return true
    end
    local bp = LP:FindFirstChild("Backpack")
    if not bp then
        bp = LP:WaitForChild("Backpack", 10)
    end
    if not bp then
        return false
    end
    local existing = bp:FindFirstChild("ScalingTool")
    if existing then
        bindTool(existing)
        return true
    end
    if State.waitConn then
        pcall(function() State.waitConn:Disconnect() end)
        State.waitConn = nil
    end
    State.waitConn = bp.ChildAdded:Connect(function(child)
        if child.Name == "ScalingTool" and not State.bound then
            if State.waitConn then
                pcall(function() State.waitConn:Disconnect() end)
                State.waitConn = nil
            end
            bindTool(child)
        end
    end)
    return false
end

-- 角色重生后旧工具实例会被销毁：清掉旧状态，重新绑定新到手的卷尺并重新禁用它里面的原版脚本
local function rebindTool()
    State.equipped = false
    State.bound = false
    State.tool = nil
    State.selPart = nil
    State.rf = nil
    clearHandles()
    showTabletPlace(false)
    if State.selection then
        State.selection.Adornee = nil
    end
    if State.gui then
        State.gui.Enabled = false
    end
    for _, key in ipairs({ "equipConn", "unequipConn" }) do
        local c = State[key]
        if c then
            pcall(function() c:Disconnect() end)
            State[key] = nil
        end
    end
    ensureBound()
end

-- ------------------------- 输入事件 -------------------------

local renderConn = nil

local function startTracking()
    if renderConn then return end
    renderConn = RunService.RenderStepped:Connect(function(dt)
        updateUiScale()
        -- 档位变化（转屏）或顶栏高度变化后重建一次界面：
        -- buildGui 里的 W/WCOL/PAD/按钮区间/TOPT 都是按建的那一刻算死的。
        -- 拖手柄时（dragStart 非空）或正在提交（committing）时先跳过，别把面板从手底下抽走。
        if State.pendingBand and State.equipped and not State.dragStart and not State.committing
            and (nowMs() - (State.lastRebuildFailAt or 0)) >= 200 then
            -- snap：直接给最终尺寸，避免转屏时看到「先缩成胶囊再长开」
            local ok = rebuildGui(true)
            if ok then
                State.pendingBand = nil
                State.lastRebuildAt = nowMs()
                State.rebuildFails = 0
            else
                -- 失败不清 pendingBand：隔 0.2 秒再试（别在一帧里连做 3 次整块构建）；
                -- 连续失败 3 次才放弃，避免死循环重建
                State.lastRebuildFailAt = nowMs()
                State.rebuildFails = (State.rebuildFails or 0) + 1
                if State.rebuildFails >= 3 then
                    State.pendingBand = nil
                    State.rebuildFails = 0
                    State.bandHits = 0
                end
            end
        end
        if State.equipped then
            refreshHover()
            tickGui(dt)
        end
    end)
end

State.inputBeganConn = UIS.InputBegan:Connect(function(input, processed)
    -- 没装备卷尺时完全不插手（否则会干扰 BuildingTool 等其他工具的点按）
    if not State.equipped then
        return
    end
    local isTouch = input.UserInputType == Enum.UserInputType.Touch
    if not isTouch and input.UserInputType ~= Enum.UserInputType.MouseButton1 then
        return
    end
    if isTouch then
        State.touchMode = true
        if guiAt(input.Position.X, input.Position.Y) then
            return
        end
        -- 原版做法：触摸被 GUI 吞掉（比如点了 TabletToolGui 的 Place）时直接 return
        if processed then
            return
        end
    elseif processed then
        return
    end
    -- 触屏用触摸点射线选方块（触屏的 mouse.Target 不更新）；手柄拖动交给引擎原生 Handles
    local target
    if isTouch then
        target = touchPart(input.Position)
        if not target then target = mouse.Target end
    else
        target = mouse.Target
    end
    local model = resolveModel(target)
    if model then
        local pp = primaryPart(model)
        if selPart() == pp and not State.handles then
            return
        end
        ensureHandles(model)
        if isTouch then
            toast("已选中 · 点「开始缩放」出现手柄", 2)
        else
            toast("拖动青色手柄缩放 · 顶部可换步长", 2)
        end
    elseif isTouch then
        showTabletPlace(false)
    end
end)

State.inputEndedConn = UIS.InputEnded:Connect(function(input)
    if input.UserInputType ~= Enum.UserInputType.MouseButton1
        and input.UserInputType ~= Enum.UserInputType.Touch then
        return
    end
    if input.UserInputType == Enum.UserInputType.MouseButton1 then
        -- 鼠标：拖到窗口外松手时 Handles 的 MouseButton1Up 不一定来，这里兜底
        local part = selPart()
        if State.dragStart and part and part.Parent then
            commit(part)
        end
        State.dragStart = nil
        unlockCamera()
        updateGui()
        return
    end
    -- 触摸：拖动正常由引擎 Handles 的 MouseButton1Up 收尾。这里延迟 0.2 秒再兜底，
    -- 避免拖动过程中的一次触摸结束（比如多指操作、手柄吞噬事件）把相机解了、提前提交。
    -- 没有拖动记录时什么都不做：别把 Place 刚上的锁解掉（那是下一次拖动要用的）。
    task.delay(0.2, function()
        if not State.dragStart then return end
        local p = selPart()
        if p and p.Parent then
            commit(p)
        end
        State.dragStart = nil
        unlockCamera()
        updateGui()
    end)
end)

-- ------------------------- 启动 / 清理 -------------------------

local function cleanup()
    if renderConn then
        renderConn:Disconnect()
        renderConn = nil
    end
    for _, key in ipairs({ "equipConn", "unequipConn", "inputBeganConn", "inputEndedConn", "waitConn", "placeConn", "characterAddedConn" }) do
        local c = State[key]
        if c then
            pcall(function() c:Disconnect() end)
            State[key] = nil
        end
    end
    clearHandles()
    showTabletPlace(false)
    unlockCamera()
    if State.selection then
        pcall(function() State.selection:Destroy() end)
        State.selection = nil
    end
    if State.gui then
        pcall(function() State.gui:Destroy() end)
        State.gui = nil
    end
    State.equipped = false
    State.bound = false
    State.tool = nil
    State.gui = nil
    State.selection = nil
    State.handles = nil
    State.hovered = nil
    State.dragStart = nil
    State.pendingBand = nil
    State.committing = nil
    State.camLocked = nil
    State.camBindCam = nil
    State.camSubject = nil
    State.touchMode = false
    State.uiScaleValue = 0
    -- 重建相关计数也清掉：否则重进游戏后第一次转屏会被旧的冷却/失败计数挡住
    State.bandHits = 0
    State.lastRebuildAt = 0
    State.lastRebuildFailAt = 0
    State.rebuildFails = 0
    State.stepChips = {}
    State.nameLabel = nil
    State.toastLabel = nil
    State.toastFrame = nil
    State.customBox = nil
    State.iconFrame = nil
    State.iconModel = nil
    State.actionBtn = nil
    State.selPart = nil
    State.placeConnected = nil
    State.axisValueLabels = {}
    State.axisFills = {}
    State.lockChips = {}
    State.uiScale = nil
    State.root = nil
    State.body = nil
    State.mini = nil
    State.dock = nil
    State.iconCam = nil
    State.markDot = nil
    State.markDotMini = nil
end

_G.__TinyRulerCleanup = cleanup

local tool = findTool()
if tool then
    bindTool(tool)
else
    toast("没找到 ScalingTool：请先把它放进背包", 3, "warn")
    ensureBound()
end

-- 重生 / 换角色：等新角色的背包恢复卷尺后重新绑定，否则重生后脚本就失效了
-- 连接存进 State，cleanup 时一起断开；回调里还要确认「当前跑的是最新一次执行的脚本」，
-- 否则旧实例重生时会把新脚本刚建好的 TinyRulerGui 拆掉
State.characterAddedConn = LP.CharacterAdded:Connect(function()
    if _G.__TinyRulerCleanup ~= cleanup then return end
    task.spawn(function()
        for _ = 1, 20 do
            task.wait(0.25)
            local bp = LP:FindFirstChild("Backpack")
            if bp and bp:FindFirstChild("ScalingTool") then
                break
            end
        end
        if _G.__TinyRulerCleanup ~= cleanup then return end
        rebindTool()
    end)
end)

startTracking()
-- 只有「装备着但界面还没建」时才需要藏起来；装备中已建好的界面别在这里关掉
if State.gui and not State.equipped then
    State.gui.Enabled = false
end
print("[TinyRuler] v" .. VERSION .. " 已就绪：装备背包里的 ScalingTool（卷尺）即可用，实测下限 0.005。")

end

--===============================================================================================
-- 10.9c 模块：卷尺 Pro
--===============================================================================================
Registry.register({
    id = "ruler",
    alias = "卷尺",
    name = "卷尺 Pro",
    desc = "把背包里的 ScalingTool 改造成下限 0.005 的卷尺（整合 TinyRuler v3.4）",

    state = {
        on = false,     -- 是否在注入时自动应用
        injected = 0,   -- 本次会话注入次数
    },

    -- 实际执行体；单独提出来便于测试替换
    runner = TinyRulerMain,

    init = function(c, mod)
        local st = mod.state
        local refs = mod.__refs or {}
        mod.__refs = refs

        -- 优先读独立键，其次用模块状态里的值（两处都写，避免旧存档缺字段）
        local saved = Store:get("ruler.on")
        if saved ~= nil then
            st.on = (saved == true)
        else
            st.on = (st.on == true)
        end
        st.injected = tonumber(st.injected) or 0

        local running = false

        local function refresh(text)
            if text and refs.state then
                refs.state.Text = "状态：" .. tostring(text)
            end
            if refs.count then
                refs.count.Text = string.format("本次已注入 %d 次", st.injected or 0)
            end
        end

        local function stopRuler()
            local cleanup = rawget(_G, "__TinyRulerCleanup")
            if type(cleanup) == "function" then
                pcall(cleanup)
            end
            running = false
            refresh("未注入")
            return true
        end

        local function launchRuler()
            if running then
                refresh("已注入（装备背包里的 ScalingTool 即可使用）")
                return true, "卷尺 Pro 已经在运行"
            end
            -- 先清掉上一个实例，避免重复执行留下两套界面
            local prev = rawget(_G, "__TinyRulerCleanup")
            if type(prev) == "function" then
                pcall(prev)
            end
            local ok, err = pcall(mod.runner)
            if not ok then
                Log.error("卷尺 Pro 注入失败：" .. tostring(err))
                refresh("注入失败")
                return false, "卷尺 Pro 注入失败：" .. tostring(err)
            end
            running = true
            st.injected = (st.injected or 0) + 1
            refresh("已注入（装备背包里的 ScalingTool 即可使用）")
            return true, "卷尺 Pro 已就绪：装备背包里的 ScalingTool（卷尺）即可使用"
        end

        mod.api = {
            launch = launchRuler,
            stop = stopRuler,
            isRunning = function()
                return running
            end,
            refresh = refresh,
        }
    end,

    enable = function(c, mod)
        -- 开关为「开」时，每次注入都自动应用（等角色与背包复制完成再注入）
        if mod.state.on and mod.api then
            task.spawn(function()
                task.wait(1.2)
                if mod.state.on and mod.api and not mod.api.isRunning() then
                    local ok, msg = mod.api.launch()
                    if not ok then
                        Notify.push(msg, "warning")
                    end
                end
            end)
        end
    end,

    disable = function(c, mod)
        if mod.api then
            mod.api.stop()
        end
    end,

    build = function(section, ui, mod)
        local st = mod.state
        local refs = mod.__refs or {}
        mod.__refs = refs

        refs.state = ui:Label(section, mod.api and mod.api.isRunning()
            and "状态：已注入（装备背包里的 ScalingTool 即可使用）" or "状态：未注入")
        refs.count = ui:Label(section, string.format("本次已注入 %d 次", st.injected or 0))

        ui:Toggle(section, "启用卷尺 Pro（记住开关，注入时自动应用）", st.on, function(on)
            st.on = on
            Store:set("ruler.on", on)
            Store:set("m.ruler", mod.state)
            if not mod.api then
                return
            end
            if on then
                local ok, msg = mod.api.launch()
                Notify.push(msg, ok and "success" or "warning")
            else
                mod.api.stop()
                Notify.push("卷尺 Pro 已卸载（重新开启或重进游戏可恢复原版卷尺）", "info")
            end
        end)

        ui:Button(section, "重新注入卷尺 Pro", function()
            if not mod.api then
                return
            end
            local ok, msg = mod.api.launch()
            Notify.push(msg, ok and "success" or "warning")
        end)

        ui:Button(section, "卸载卷尺 Pro", function()
            if not mod.api then
                return
            end
            mod.api.stop()
            Notify.push("卷尺 Pro 已卸载", "info")
        end)

        ui:Label(section, "整合自 TinyRuler v3.4：把背包里的 ScalingTool 改造成下限 0.005 的卷尺，左侧停靠面板；电脑选方块后拖青色手柄，手机点「开始缩放」。")
        ui:Label(section, "服务端规则照旧：只能缩自己名下、建造区内、库存足够的普通方块；未生效会自动回滚尺寸。")
        ui:Label(section, "它会临时禁用原版卷尺的客户端脚本，重新进游戏才恢复；关闭本开关会一并清理它建的界面。")
    end,
})

--===============================================================================================
-- 16.7 模块：扳手 Pro（整合 BABFT_WrenchPro v1.59）
--   整份源码原样包进 WrenchProMain()，只负责在开关打开时注入 / 关闭时清理。
--   它自带 _G.__WrenchProCleanup，重新注入前会先调一次，不会留下两套界面。
--===============================================================================================
local function WrenchProMain()
-- ============================================================
-- WrenchPro · BABFT 扳手 Pro — v1.64 「SERVO KEYS」
--
-- 原版扳手（BindTool）的流程：点座位 → 点一块 → 给每个动作按一次键
-- → 服务器连线 → 清空。结果是「一个座位 + 一块」一轮，几十个轮子就要重复几十遍。
--
-- 本版只重写「选择层」和「界面层」，提交仍然是原版同一个远程函数：
--   BindTool.RF:InvokeServer(动作组, 控制器, 键位表, 是否全已连上, 是否开关输入)
--   动作组 = { [动作名] = { 该动作的 Bind 节点, ... } }
--
-- 界面（v1.21 · 全部重做）：
--   · 精密仪器 / 制图板 HUD：近黑石墨面板、单一冷青强调色、紫罗兰只留给控制器；
--   · 左侧 2px 渐变边缘轨、顶部 1px 环境光、发丝分隔线、mono 小字标签；
--   · 巨型 GothamBlack 读数（滚动计数 + 「+N」增量），右侧两行动作组 / BIND 小表；
--   · 桌面 348×434、触摸 330×384 两套坐标各自排版，再按视口夹取缩放；
--   · 动作行 stagger 入场、键帽按压 1px、开关滑块 0.22s、主按钮斜光 + 波纹；
--   · 折叠态是一条 52×210 的竖脊（W 字牌 + 竖排 WRENCH PRO + 计数圆）；
--   · Toast 顶部堆叠（桌面顶部居中，触摸左下、hotbar 上方），按内容算高，底部进度线按停留时长排空；
--   · 改键：电脑弹按键捕获卡，手机弹输入法键盘卡（带 18 个常用键帽兜底）。
--
-- 功能：
--   · 框选：按住左键拖矩形，矩形内「自己的、可连线方块」全部选中；
--     手机上双指各按一角定框，框选期间锁相机旋转，镜头不会跑；
--   · Shift / Ctrl 加选；点方块切换；裸点空地不动作，Shift / Ctrl 点空地才清空；
--   · 控制器 = 驾驶座 SeatInput 优先；没有座位时才用 SwitchInput；v1.58 起非座位只挡改键，
--     逻辑门 / 延迟的「互联」不再混进动作组；
--   · 「连接」一次提交：所有选中方块按动作名分组，同名动作共用一把键；
--   · 自动键位（默认开）：W/S/A/D/Q/E… 依次分配，写进玩家属性，下次执行沿用；
--     关掉后回到原版手感：每个动作弹一次「请按下按键」；
--   · 动作行右侧的键帽，点一下就能单独改键（桌面按新键 / 触摸点选键盘）；
--   · v1.53 改键解绑前预检 PPart.Att，失败回滚已断开的正向连接；
--   · v1.54 收尾：框选 UI 父级、首连 dirty、手动提交 watchdog、键位落地复核与回滚误报修正；
--   · v1.55 只接管名字为 BindTool 的扳手：螺丝刀 / 抹子等其它带 RF 的工具不再被误绑、误禁用原版脚本；
--   · v1.56 键位落地核对改为读节点的全部 DefaultInputKeyCode：同一个 Bind 节点有键盘 / 手柄多个值时，
--     不再只抓到第一个就误报“没落地”；
--   · v1.57 轮向贴片改回轮胎后侧：沿座位 / ControllerRef 的车头方向往车尾推，正面朝车尾，
--     不再沿车侧向贴到轮子侧面；
--   · v1.58 驾驶座专属改键：只有 SeatInput（驾驶座）作为控制器时才列出动作组 / 键位；
--     逻辑门、延迟等「互联」即使有 Bind 节点，也不再显示为可改键动作组；
--   · v1.59 修 18 秒 watchdog 误报：提交已经正常结束，旧 watchdog 仍按 submitId 触发
--     “提交等太久了”；现在 watchdog 同时检查 submitRunning，结束过的提交不再弹；
--   · v1.60 键位核对改为重新扫目标块的新 Bind 节点：带键位重写会先解绑再绑定，
--     旧 groups 里的节点可能已被服务端替换；继续核对旧节点会把“成功”误报成没落地；
--   · v1.61 第 5 个参数不再恒发 true：原版 active() 里桌面驾驶座是 false，
--     恒发 true 会被服务端当成开关，DefaultInputKeyCode 不写；
--     实测 Backward/Forward/Left/Right 节点仍是 115/119/97/100 的默认键，键位表却发了 121/117/119/115；
--   · v1.62 不再拿本地 Bind 节点回读当“没落地”判据：你早前实测过按键已生效，
--     但本地节点仍保留默认值；服务端的键位不一定回写客户端 IntValue，
--     继续对比只会稳定误报。RF 成功即清 dirty，节点回读只进日志；
--   · v1.63 键位写入按独立建造脚本 / ReSwift 的 rebind 路径复刻：
--     驾驶座只把「轮子 / 电机」这类 fblr 目标的 BindUp/Down/Left/Right 收进键位表，
--     先 UnbindRF 清掉旧绑定 → 等 Beam 和 ControllerRef 都消失 → 再用
--     RF(..., {控制器}, 键位表, false, true) 全新绑定；动作名按绑定点名翻译，
--     不再直接把节点 ActionName 当成服务端动作名；
--   · v1.64 修正 v1.63 漏掉伺服 / 活塞的问题：驾驶座下面的 Servo 也走
--     BindLeft/Right → Left/Right，Piston 走 BindDown/Up → Pull/Push；
--     键位表不再按 fblr 目标过滤，而是按目标方块类型翻译动作名；
--     同时每次脚本启动清掉上一轮保存的动作键位，动作组不再沿用上次设置；
--   · v1.51 点版本号打开二级菜单，日志开关默认关；
--   · 左侧 Dock：选中数 / 控制器 / 动作组 / 键位 / 连接 / 清空 / 解除。
--
-- 用法：
--   先在背包里「卸下」扳手再执行本脚本（执行时已装备也行，脚本会先帮你卸下），
--   然后重新装备扳手：拖动框选 → 点「连接」→ 完。重新进游戏恢复原版扳手。
--
-- 注意：
--   · 服务端规则仍然生效：只能连自己名下的方块、建造区内、普通可连方块；
--   · 目标方块放置时必须开着 MakeBinds，否则没有 Bind 节点，连不上（界面会提示）；
--   · 原版允许拿鼠标左键当键位，本版只吃键盘 / 手柄键，避免和框选抢左键。
-- ============================================================

local Players = game:GetService("Players")
local UIS = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local TweenService = game:GetService("TweenService")
local GuiService = game:GetService("GuiService")
local TextService = game:GetService("TextService")
local RS = game:GetService("ReplicatedStorage")

local LP = Players.LocalPlayer
local mouse = LP:GetMouse()

local VERSION = "1.64"

-- 日志策略（v1.34）：正常流程一律静默，只有异常 / 需要用户处置时才输出。
-- 执行器控制台有 350 行/秒上限，超了直接丢行（就是 "console lines dropped" 那条 warn）。
-- 要看全过程就把 VERBOSE 改 true。
local VERBOSE = false
local logvImpl = print
pcall(function() getgenv().__BABFT_LOG_ON = false end)
local function logv(...)
	if VERBOSE then logvImpl(...) end
end
local reportImpl = print
local function report(...)
	print(...)
end
local CAM_BIND = "WrenchProCamLock"

-- ------------------------- 配色 -------------------------

local PAL = {
	void    = Color3.fromRGB(6, 7, 10),
	panel   = Color3.fromRGB(13, 15, 19),
	panelTop= Color3.fromRGB(17, 19, 24),
	card    = Color3.fromRGB(22, 25, 32),
	row     = Color3.fromRGB(18, 21, 27),
	text    = Color3.fromRGB(241, 245, 251),
	sub     = Color3.fromRGB(150, 160, 178),
	faint   = Color3.fromRGB(98, 108, 124),
	line    = Color3.fromRGB(255, 255, 255),
	accent  = Color3.fromRGB(86, 214, 240),
	accent2 = Color3.fromRGB(132, 240, 212),
	ctrl    = Color3.fromRGB(170, 136, 255),
	ok      = Color3.fromRGB(126, 228, 180),
	warn    = Color3.fromRGB(244, 180, 104),
	danger  = Color3.fromRGB(246, 124, 126),
}

local EASE_SOFT = TweenInfo.new(0.18, Enum.EasingStyle.Sine, Enum.EasingDirection.Out)
local EASE_SNAP = TweenInfo.new(0.22, Enum.EasingStyle.Quart, Enum.EasingDirection.Out)
local EASE_BACK = TweenInfo.new(0.32, Enum.EasingStyle.Back, Enum.EasingDirection.Out)

-- ------------------------- 状态 -------------------------

local State = {
	tool = nil,
	rf = nil,
	unbindRF = nil,
	equipped = false,
	bound = false,

	gui = nil,
	root = nil,
	dock = nil,
	mini = nil,
	scale = 1,

	sel = {},          -- [model] = SelectionBox
	order = {},        -- 选中顺序
	controller = nil,

	hoverSB = nil,
	boxOn = true,
	autoKey = true,

	sig = "",
	sigBuilt = false,
	lastCount = nil,

	list = nil,
	listFade = nil,
	dockHeight = 434,
	dockWidth = 348,

	countLabel = nil,
	statGroups = nil,
	statBinds = nil,
	miniLabel = nil,
	ctrlLabel = nil,
	ctrlTag = nil,
	ctrlTagLabel = nil,
	ctrlTagStroke = nil,

	btnConnect = nil,
	btnConnectLabel = nil,
	btnConnectArrow = nil,
	btnVeil = nil,
	btnSheen = nil,
	btnDots = nil,
	btnReady = false,
	wasReady = false,
	btnClear = nil,
	btnUnbind = nil,
	btnUnbindLabel = nil,

	swBox = nil,
	swAuto = nil,
	logOn = false,
	logMenu = nil,
	logCatcher = nil,
	toggleLogMenu = nil,
	swLog = nil,

	footer = nil,
	hair1 = nil,
	edgeRail = nil,
	uiScale = nil,
	miniScale = nil,
	num = {},
	rows = {},

	busy = nil,
	busyToken = 0,
	deltaAt = 0,
	introToken = 0,

	toastHost = nil,
	toasts = {},
	toastSeq = 0,

	keysDirty = false,  -- 手动改过键，下次提交要强制让服务端重写键位
	keysRev = 0,        -- 手动改键版本号：提交后的异步核对不能把新改动误清掉

	boxFrame = nil,
	boxStroke = nil,
	boxBrackets = {},
	boxCount = nil,
	boxCountText = nil,
	boxDims = nil,
	boxDimsText = nil,

	promptHost = nil,
	promptFrame = nil,
	promptCard = nil,
	promptCardScale = nil,
	promptTitle = nil,
	promptSub = nil,
	promptKeyCap = nil,
	promptKeyStroke = nil,
	promptKeyLabel = nil,
	promptLine = nil,
	promptScale = nil,
	promptPulse = nil,
	promptCancel = nil,
	promptToken = 0,
	prompting = false,

	picker = nil,        -- 触摸端改键面板
	pickerCard = nil,
	pickerScale = nil,
	pickerTitle = nil,
	pickerChip = nil,
	pickerInput = nil,
	pickerStatus = nil,
	pickerCb = nil,
	pickerAction = nil,

	press = nil,       -- 当前指针按下状态
	camLocked = false,
	hoverAt = 0,
	frames = 0,
}

local KeyMap = {}      -- 动作名 -> KeyCode 名称
local Scan = { t = -100, list = {} }
local OwnCache = {}

-- 前向声明：这些函数在下面才写完整实现，但前面的闭包要引用
local refreshUi
local setBusy
local collapseDock, expandDock
local cleanup
local lockCamera, unlockCamera

-- ------------------------- 上一次执行的清理 -------------------------

-- 如果上一份 v1.54 把别的 RF 工具误当成扳手并禁用了它的 LocalScript，
-- 这里留下标记；新实例启动时只修复这些“非 BindTool 且带 RF”的工具脚本。
_G.__WrenchProHadOld = type(_G.__WrenchProCleanup) == "function"
if _G.__WrenchProCleanup then
	pcall(_G.__WrenchProCleanup)
end

-- ------------------------- 基础工具 -------------------------

local activeTweens = setmetatable({}, { __mode = "k" })

local function mk(class, props, parent)
	local inst = Instance.new(class)
	if props then
		for k, v in pairs(props) do
			local ok, err = pcall(function() inst[k] = v end)
			if not ok then
				warn("[WrenchPro] " .. tostring(class) .. "." .. tostring(k) .. " 设置失败：" .. tostring(err))
			end
		end
	end
	if parent then inst.Parent = parent end
	return inst
end

local function corner(obj, r)
	local ok, res = pcall(function()
		local c = Instance.new("UICorner")
		c.CornerRadius = UDim.new(0, r)
		c.Parent = obj
		return c
	end)
	if not ok then warn("[WrenchPro] UICorner 失败：" .. tostring(res)) end
	return ok and res or nil
end

local function stroke(obj, color, transparency, thickness)
	local ok, res = pcall(function()
		local s = Instance.new("UIStroke")
		s.Color = color or Color3.new(1, 1, 1)
		s.Transparency = transparency or 0.8
		s.Thickness = thickness or 1
		s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
		s.Parent = obj
		return s
	end)
	if not ok then warn("[WrenchPro] UIStroke 失败：" .. tostring(res)) end
	return ok and res or nil
end

local function grad(obj, colorSeq, rot, transSeq)
	local ok, res = pcall(function()
		local g = Instance.new("UIGradient")
		g.Color = colorSeq
		g.Rotation = rot or 0
		if transSeq then g.Transparency = transSeq end
		g.Parent = obj
		return g
	end)
	if not ok then warn("[WrenchPro] UIGradient 失败：" .. tostring(res)) end
	return ok and res or nil
end

local function tw(obj, props, info)
	if not obj or not obj.Parent then return nil end
	local prev = activeTweens[obj]
	if prev then pcall(function() prev:Cancel() end) end
	local t = TweenService:Create(obj, info or EASE_SNAP, props)
	activeTweens[obj] = t
	t:Play()
	return t
end

local function mobile()
	return UIS.TouchEnabled   -- Onyx 整合改动：不再要求无鼠标
end

local function curCam()
	return workspace.CurrentCamera
end

-- 触摸/鼠标点在面板上就放行给界面，别当成框选起点
local function insideGui(gui, pos)
	if not gui or not gui.Parent then return false end
	local ap = gui.AbsolutePosition
	local as = gui.AbsoluteSize
	if not (ap and as) then return false end
	return pos.X >= ap.X and pos.X <= ap.X + as.X and pos.Y >= ap.Y and pos.Y <= ap.Y + as.Y
end

local function overUI(pos)
	if State.dock and State.dock.Visible and insideGui(State.dock, pos) then return true end
	if State.mini and State.mini.Visible and insideGui(State.mini, pos) then return true end
	-- 改键面板铺满全屏：开着的时候任何点按都不该算框选
	if State.picker and State.picker.Visible then return true end
	if State.promptFrame and State.promptFrame.Visible and insideGui(State.promptFrame, pos) then return true end
	if State.toastHost and State.toastHost.Visible and insideGui(State.toastHost, pos) then return true end
	return false
end

local function shiftDown()
	return UIS:IsKeyDown(Enum.KeyCode.LeftShift)
		or UIS:IsKeyDown(Enum.KeyCode.RightShift)
		or UIS:IsKeyDown(Enum.KeyCode.LeftControl)
		or UIS:IsKeyDown(Enum.KeyCode.RightControl)
end

-- 指针位置：触摸用 input.Position，鼠标用 mouse.X/Y（都在「含顶栏」的屏幕坐标里）
local function pointerPos(input)
	if input and input.UserInputType == Enum.UserInputType.Touch then
		return Vector2.new(input.Position.X, input.Position.Y)
	end
	return Vector2.new(mouse.X, mouse.Y)
end

-- 屏幕坐标 → 射线。鼠标 / 触摸的坐标都含顶栏，用 ScreenPointToRay（它自己会扣 inset）；
-- ViewportPointToRay 要的是不含 inset 的视口坐标，混用会整体偏一条顶栏的高度
local function rayAt(pos)
	local cam = curCam()
	if not cam then return nil end
	local ok, ray = pcall(function()
		return cam:ScreenPointToRay(pos.X, pos.Y)
	end)
	if not ok or not ray then return nil end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local skip = {}
	local char = LP.Character
	if char then table.insert(skip, char) end
	table.insert(skip, cam)
	params.FilterDescendantsInstances = skip
	local hit = workspace:Raycast(ray.Origin, ray.Direction * 800, params)
	if not hit then return nil end
	return hit.Instance
end

-- 方块投影到屏幕（WorldToScreenPoint 含 GuiInset，和 mouse.X/Y 同坐标系）
local function project(p)
	local cam = curCam()
	if not cam or not p then return nil end
	local ok, sp, on = pcall(function()
		local v, b = cam:WorldToScreenPoint(p)
		return v, b
	end)
	if not ok or not sp then return nil end
	if on == false then return nil end
	return Vector2.new(sp.X, sp.Y)
end

-- ------------------------- 方块归属 / 枚举 -------------------------

local GetBlockInfo
do
	local ok, mod = pcall(function()
		return require(RS.Scripts.GetBlockInfo)
	end)
	if ok and type(mod) == "function" then
		GetBlockInfo = mod
	else
		warn("[WrenchPro] GetBlockInfo 载入失败：" .. tostring(mod))
		GetBlockInfo = nil
	end
end

local folderCache = { t = -100, list = {} }

local function myBlockFolders()
	local now = os.clock()
	if now - folderCache.t < 1 then return folderCache.list end
	local root = workspace:FindFirstChild("Blocks")
	local out = {}
	if not root then
		folderCache.t = now
		folderCache.list = out
		return out
	end
	local seen = {}
	local function add(pl)
		if not pl or seen[pl] then return end
		seen[pl] = true
		local f = root:FindFirstChild(pl.Name)
		if f then table.insert(out, f) end
	end
	add(LP)
	local settings = LP:FindFirstChild("Settings")
	local share = settings and settings:FindFirstChild("ShareBlocks")
	if share and share.Value then
		local team = LP:FindFirstChild("Team")
		local leader = team and team:FindFirstChild("TeamLeader")
		local name = leader and leader.Value
		if name and name ~= LP.Name then add(Players:FindFirstChild(tostring(name))) end
	end
	folderCache.t = now
	folderCache.list = out
	return out
end

local function partInMyFolder(part)
	local folder = part
	local root = workspace:FindFirstChild("Blocks")
	local guard = 0
	while folder and folder.Parent and folder.Parent ~= root and guard < 6 do
		folder = folder.Parent
		guard = guard + 1
	end
	if not folder then return nil end
	for _, f in ipairs(myBlockFolders()) do
		if f == folder then return folder end
	end
	return nil
end

-- 统一入口：返回 (方块 Model, 所属文件夹, 是否可操作)
local function blockInfo(part)
	if not part then return nil, nil, false end
	if GetBlockInfo then
		local ok, a, b, c = pcall(function()
			return GetBlockInfo(part, LP)
		end)
		if ok then
			if a then return a, b, c end
			return nil, nil, false
		end
	end
	-- 兜底：自己沿祖先找带 PrimaryPart 的 Model
	local m = part
	if part:IsA("Model") then
		m = part
	else
		m = part:FindFirstAncestorOfClass("Model")
	end
	local guard = 0
	while m and guard < 6 do
		guard = guard + 1
		if m.PrimaryPart then
			-- 文件夹必须是我自己的
			local folder = m.Parent
			local found = false
			for _, f in ipairs(myBlockFolders()) do
				if f == folder then found = true end
			end
			return m, folder, found
		end
		m = m:FindFirstAncestorOfClass("Model")
	end
	return nil, nil, false
end

-- 可连线方块：原版 canSelect 的判据（有 ControllerId / ControllerRefTemplate）
local function hasMark(model)
	if not model then return false end
	if model:FindFirstChild("ControllerId") then return true end
	if model:FindFirstChild("ControllerRefTemplate") then return true end
	local ok, found = pcall(function()
		return model:FindFirstChild("ControllerId", true) ~= nil
	end)
	return (ok and found == true)
end

local function isControllerItem(model)
	if not model then return false end
	local ok, a = pcall(function() return CollectionService:HasTag(model, "SeatInput") end)
	local ok2, b = pcall(function() return CollectionService:HasTag(model, "SwitchInput") end)
	return (ok and a) or (ok2 and b)
end

local function isB2(model)
	local ok, v = pcall(function() return CollectionService:HasTag(model, "B2") end)
	return ok and v or false
end

-- 座位（SeatInput）：座位永远是「起点」，不管先点后点
local function isSeatTagged(model)
	local ok, v = pcall(function() return CollectionService:HasTag(model, "SeatInput") end)
	return ok and v or false
end

-- v1.64：照独立建造脚本 SPECIAL.ACTION_OF 的完整表来，不再只认 fblr。
-- 轮子 / 电机：BindUp/Down/Left/Right → Forward/Backward/Left/Right，
--   BindFire / BindActivate 也归到 Forward（建造脚本就是这么兜的）；
-- 伺服：BindLeft/Right → Left/Right，BindFire/Activate → Left；
-- 活塞：BindDown/Up → Pull/Push，BindFire/Activate → Pull。
-- 门 / 灯 / 摄像头这类只有 Activate 的目标保留节点 ActionName（通常就是 Activate）。
State.fblrTargets = {
	BoatMotor = true, BoatMotorUltra = true, BoatMotorWinter = true,
	BackWheelCookie = true, BackWheelMint = true,
	FrontWheelCookie = true, FrontWheelMint = true,
	HugeMotor = true, Motor = true, BackWheel = true, FrontWheel = true,
	HugeFrontWheel = true, HugeBackWheel = true,
}
State.seatBindAction = {
	BindUp = "Forward", BindDown = "Backward",
	BindLeft = "Left", BindRight = "Right",
	BindFire = "Forward", BindActivate = "Forward",
}
State.servoBindAction = {
	BindLeft = "Left", BindRight = "Right",
	BindFire = "Left", BindActivate = "Left",
}
State.pistonBindAction = {
	BindDown = "Pull", BindUp = "Push",
	BindFire = "Pull", BindActivate = "Pull",
}
function State.bindActionFor(model, bindName, fallback)
	if not model then return fallback end
	local name = tostring(model.Name or "")
	local map = nil
	if State.fblrTargets[name] then
		map = State.seatBindAction
	elseif name == "Servo" then
		map = State.servoBindAction
	elseif name == "Piston" then
		map = State.pistonBindAction
	end
	if map then
		return map[tostring(bindName or "")] or fallback
	end
	return fallback
end
function State.isFblrTarget(model)
	if not model then return false end
	local name = tostring(model.Name or "")
	if State.fblrTargets[name] then return true end
	local pp = model.FindFirstChild and model:FindFirstChild("PPart")
	if pp and State.fblrTargets[tostring(pp.Name or "")] then return true end
	return false
end

local function collectBlocks()
	local now = os.clock()
	if now - Scan.t < 0.6 then return Scan.list end
	local root = workspace:FindFirstChild("Blocks")
	local out = {}
	local function addCand(cand)
		if not cand then return end
		local model, _, owned = blockInfo(cand)
		if owned and model and model.PrimaryPart and hasMark(model) then
			table.insert(out, model)
		end
	end
	-- 方块可能在 Blocks/<玩家>/<方块>，也可能多套一层分组；最多往下找两层
	local function walk(container, depth)
		for _, child in ipairs(container:GetChildren()) do
			if child:IsA("Model") and child.PrimaryPart then
				addCand(child)
			elseif depth < 2 then
				walk(child, depth + 1)
			end
		end
	end
	if root then
		for _, group in ipairs(root:GetChildren()) do
			walk(group, 0)
		end
	end
	Scan.t = now
	Scan.list = out
	return out
end

local function refreshScan()
	Scan.t = -100
	OwnCache = {}
end

-- ------------------------- 选中层 -------------------------

local function sbColor(model)
	if model == State.controller then return PAL.ctrl end
	return PAL.accent
end

local function makeSB(model)
	local sb = Instance.new("SelectionBox")
	sb.Name = "WrenchProSB"
	sb.Adornee = model
	sb.Color3 = sbColor(model)
	sb.SurfaceColor3 = sbColor(model)
	sb.SurfaceTransparency = 0.55
	sb.LineThickness = 0.05
	sb.Parent = model
	return sb
end

-- 前向声明：选区一动就要重算「显哪些线」，但显线的实现要等 ownerModel 定义好
local refreshBeams, scheduleBeams

local function selectedCount()
	local n = 0
	for model, sb in pairs(State.sel) do
		if model.Parent then
			n = n + 1
		else
			State.sel[model] = nil
			if sb then pcall(function() sb:Destroy() end) end
		end
	end
	-- State.order 也要同步剔除已销毁的块：否则后续日志 / 解除还会读到死实例的名字
	local alive = {}
	for _, m in ipairs(State.order) do
		if m.Parent then table.insert(alive, m) end
	end
	State.order = alive
	if State.controller and not State.controller.Parent then
		State.controller = nil
		for _, m in ipairs(State.order) do
			if isControllerItem(m) then
				State.controller = m
				break
			end
		end
	end
	return n
end

local function clearSelection()
	for model, sb in pairs(State.sel) do
		if sb then pcall(function() sb:Destroy() end) end
	end
	State.sel = {}
	State.order = {}
	State.controller = nil
	if scheduleBeams then scheduleBeams() end
end

-- 前向声明：deselect 里会重画新的控制器，但 paint 的实体在后面
local paint

local function deselect(model)
	local sb = State.sel[model]
	if sb then pcall(function() sb:Destroy() end) end
	State.sel[model] = nil
	for i, m in ipairs(State.order) do
		if m == model then
			table.remove(State.order, i)
			break
		end
	end
	if State.controller == model then
		State.controller = nil
		for _, m in ipairs(State.order) do
			if isControllerItem(m) then
				State.controller = m
			end
		end
		if State.controller then
			paint(State.controller)
		end
	end
	if scheduleBeams then scheduleBeams() end
end

paint = function(model)
	local sb = State.sel[model]
	if not sb then return end
	local c = sbColor(model)
	pcall(function()
		sb.Color3 = c
		sb.SurfaceColor3 = c
		sb.SurfaceTransparency = (model == State.controller) and 0.4 or 0.55
	end)
end

-- 只重画新旧控制器两块，避免每加一块都全量重画（大框选时是 O(n²)）
local function setController(model)
	if State.controller == model then return end
	local old = State.controller
	State.controller = model
	if old then paint(old) end
	if model then paint(model) end
end

local function addSelection(model)
	if not model or State.sel[model] then return end
	State.sel[model] = makeSB(model)
	table.insert(State.order, model)
	if isControllerItem(model) then
		-- v1.20：方向由「谁先点」决定，所以控制器只在还没有主控制器、或者点了座位时才更新；
		-- 以前这里是「谁最后点谁是控制器」，A→B 会被连成 B→A。
		local old = State.controller
		if not old or isSeatTagged(model) then
			setController(model)
		end
	end
	if scheduleBeams then scheduleBeams() end
end

local function setSelection(model)
	clearSelection()
	addSelection(model)
end

-- ------------------------- 控制器 / 动作组 -------------------------

-- v1.20：方向按「谁先点」定。照 BindTool.txt 的 getControllerItem（第 237 行）来：
--   按选中顺序（t2 是点击顺序插入）走一遍，返回**第一个**带 SeatInput / SwitchInput 且不是 B2 的方块；
--   只有全都带 B2 时，才退回第一个 B2。
--   我们以前是「谁最后点谁是控制器」，于是先点 A 再点 B 会被连成 B→A（方向反了）。
local function pickController()
	local b2 = nil
	local first = nil
	for _, model in ipairs(State.order) do
		if model.Parent and isControllerItem(model) then
			if not isB2(model) then
				-- v1.58：座位优先。选区里同时有驾驶座和开关 / 逻辑门时，
				-- 只有座位能改键，所以不能因为开关先被选中就拿它当控制器。
				if isSeatTagged(model) then
					return model
				end
				if not first then first = model end
			elseif not b2 then
				b2 = model
			end
		end
	end
	return first or b2
end

local function bindNodesOf(model)
	local out = {}
	for _, child in ipairs(model:GetChildren()) do
		local name = child.Name
		if #name >= 4 and string.sub(name, 1, 4) == "Bind" and name ~= "BindingSB" and name ~= "WrenchProSB" then
			local an = child:FindFirstChild("ActionName")
			if an and an:IsA("StringValue") and an.Value ~= "" then
				table.insert(out, { node = child, action = an.Value })
			end
		end
	end
	return out
end

-- v1.58：这块方块当前是不是「由这个控制器直接控制」。
-- BABFT 会把控制器写进被控块的 ControllerRef；逻辑门 / 延迟之间的互联，
-- ControllerRef 指向的是门 / 延迟本身，不是驾驶座。只有 ControllerRef 指向
-- 当前驾驶座的块，键位才是玩家输入、才能改。
local function controllerRefOf(model)
	local ok, inst = pcall(function()
		return model:FindFirstChild("ControllerRef", true)
	end)
	if ok and inst and inst:IsA("ObjectValue") then
		return inst
	end
	return nil
end

local function isKeyBindTarget(model, controller)
	if not (model and controller) then return false end
	if not isSeatTagged(controller) then return false end
	local cref = controllerRefOf(model)
	-- 没有 ControllerRef 的块可能是还没连的新目标，保留它，别把首次连接挡掉；
	-- 只有明确指向「别的控制器」的块才排除。
	if cref and cref.Value and cref.Value ~= controller then
		return false
	end
	return true
end

-- 返回 动作组表 / 动作顺序 / Bind 节点总数 / 没有 Bind 的方块数 / 被跳过的非驾驶座 Bind 数
-- v1.58：keyOnly=true 时只有驾驶座（SeatInput）才收集可改键的动作组。
-- 逻辑门、延迟之类方块之间的「互联」也有 Bind 节点，但它们的 ControllerRef
-- 指向门 / 延迟，不是驾驶座，键位写不进去；把这些节点从界面和键位提交里剔掉。
-- keyOnly=false 仍按原版收集全部 Bind，只用于非驾驶座的「只连接、不改键」。
local function collectGroups(controller, keyOnly)
	if keyOnly == nil then keyOnly = true end
	local groups = {}
	local order = {}
	local count = 0
	local emptyBlocks = 0
	local skipped = 0
	if keyOnly and not (controller and isSeatTagged(controller)) then
		return groups, order, count, emptyBlocks, skipped
	end
	for _, model in ipairs(State.order) do
		if model.Parent and model ~= controller then
			local list = bindNodesOf(model)
			if #list == 0 then
				emptyBlocks = emptyBlocks + 1
			elseif keyOnly and not isKeyBindTarget(model, controller) then
				skipped = skipped + #list
			else
				for _, item in ipairs(list) do
					local a = item.action
					-- v1.64：驾驶座下所有直接目标都按方块类型翻译动作名。
					-- 轮子 / 伺服 / 活塞各有一套绑定点名映射，不能只认 fblr。
					if keyOnly and isSeatTagged(controller) then
						a = State.bindActionFor(model, item.node.Name, a)
					end
					if not groups[a] then
						groups[a] = {}
						table.insert(order, a)
					end
					table.insert(groups[a], item.node)
					count = count + 1
				end
			end
		end
	end
	-- 动作多的组排前面：自动键位时主力动作（比如所有轮子的 Roll）先拿 W
	table.sort(order, function(a, b)
		local na = groups[a] and #groups[a] or 0
		local nb = groups[b] and #groups[b] or 0
		if na ~= nb then return na > nb end
		return a < b
	end)
	return groups, order, count, emptyBlocks, skipped
end

-- 从一个 Attachment 往上找它属于自己的那块方块 Model（中间可能隔着 PPart，也可能直接就挂在 Model 上）
local function ownerModel(inst)
	local cur = inst
	for _ = 1, 6 do
		if not cur then return nil end
		if cur:IsA("Model") then return cur end
		cur = cur.Parent
	end
	return nil
end

-- Bind 节点本身也可能是一个 Model（原版 BindDown / BindUp 就是 Model），
-- ownerModel(node) 会停在节点自己身上，把「目标块」当成 Bind 节点，
-- 后面的 PPart.Att 检查、UnbindRF 目标、isFblrTarget 全部认错。
-- 从节点的父级往上找第一个 Model，才是绑在哪个方块上。
local function blockOfBind(node)
	local cur = node and node.Parent
	for _ = 1, 6 do
		if not cur then break end
		if cur:IsA("Model") then return cur end
		cur = cur.Parent
	end
	return ownerModel(node)
end

local function allConnected(groups, controller)
	if not controller then return false end
	for _, list in pairs(groups) do
		for _, node in ipairs(list) do
			local block = blockOfBind(node)
			local linked = false
			if block then
				for _, c in ipairs(controller:GetChildren()) do
					if c:IsA("Beam") and c.Attachment1 and c.Attachment1.Parent
						and ownerModel(c.Attachment1.Parent) == block then
						linked = true
						break
					end
				end
			end
			if not linked then return false end
		end
	end
	return true
end

-- Beam 是挂在控制器身上的，一根 Beam 对应「控制器 → 一块方块」，与动作组数量无关
local function beamTo(controller, model)
	local ok, found = pcall(function()
		-- 常见形态：Beam 挂在控制器下面
		for _, d in ipairs(controller:GetChildren()) do
			if d:IsA("Beam") then
				local a1 = d.Attachment1 and d.Attachment1.Parent
				local a0 = d.Attachment0 and d.Attachment0.Parent
				if ownerModel(a1) == model or ownerModel(a0) == model then return true end
				if d.Attachment1 == model or d.Attachment0 == model then return true end
			end
		end
		-- 另一种形态：线挂在方块那一侧
		for _, d in ipairs(model:GetDescendants()) do
			if d:IsA("Beam") then
				local a1 = d.Attachment1 and d.Attachment1.Parent
				local a0 = d.Attachment0 and d.Attachment0.Parent
				if ownerModel(a1) == controller or ownerModel(a0) == controller then return true end
				if d.Attachment1 == controller or d.Attachment0 == controller then return true end
			end
		end
		return false
	end)
	return ok and found
end

-- 显线：照原版 updateVisuals（BindTool.txt 行 335–439）的三档规则
--   ① 没装备        → 全部关掉
--   ② 装备、没选中   → 全部打开（场上已有的线全看得见）
--   ③ 装备、有选中   → 只打开「Attachment0 或 Attachment1 任一端落在选中方块里」的线，其余强制关掉
--     原版就是靠这一步「只留相关的线」，其余 Beam 一律 Enabled=false，并挂守卫防止被改回来。
local BeamWanted = setmetatable({}, {__mode = "k"}) -- Beam → 期望的 Enabled（弱键，销毁后自动回收）
local BeamGuardConns = {}
local BeamGuardLock = {}
local beamToken = 0

local function setBeamsVisible(on)
	pcall(function()
		for _, b in ipairs(CollectionService:GetTagged("Beam")) do
			if b:IsA("Beam") then
				BeamWanted[b] = on
				if b.Enabled ~= on then b.Enabled = on end
			end
		end
	end)
end

-- 一根线算不算「跟选中有关」：两端各往上找所属方块，任一端在选集中就算
local function beamTouchesSelection(b)
	local a0, a1 = b.Attachment0, b.Attachment1
	if a0 then
		local m = ownerModel(a0.Parent)
		if m and State.sel[m] then return true end
	end
	if a1 then
		local m = ownerModel(a1.Parent)
		if m and State.sel[m] then return true end
	end
	return false
end

refreshBeams = function()
	local beams = CollectionService:GetTagged("Beam")
	local hasSel = selectedCount() > 0
	for _, b in ipairs(beams) do
		if b:IsA("Beam") then
			local want
			if not State.equipped then
				want = false
			elseif not hasSel then
				want = true
			else
				want = beamTouchesSelection(b)
			end
			BeamWanted[b] = want
			if b.Enabled ~= want then b.Enabled = want end
		end
	end
	-- 不再挂 Enabled 变更守卫（在 EnabledChanged 里改 Enabled 会触发 re-entrancy 上限报错，
-- 甚至把 task.defer 递归到 80 层）。改成低频心跳：每 0.6 秒把该显示的线重新对齐一次，
-- 别的逻辑抢着改也会被拉回来，但永远不在事件回调里动它。
end

local function applyBeamWanted()
	local hasSel = selectedCount() > 0
	for _, b in ipairs(CollectionService:GetTagged("Beam")) do
		if b:IsA("Beam") then
			local want
			if not State.equipped then
				want = false
			elseif not hasSel then
				want = true
			else
				want = BeamWanted[b]
				if want == nil then want = beamTouchesSelection(b) end
			end
			BeamWanted[b] = want
			if b.Enabled ~= want then b.Enabled = want end
		end
	end
end

-- 心跳对齐：挂在 RunService.Heartbeat 上按 0.6 秒节流，不开死循环协程
pcall(function()
	local rs = game:GetService("RunService")
	local last = 0
	State.heartbeatConn = rs.Heartbeat:Connect(function()
		if State.updateWheelTagCFrames then pcall(State.updateWheelTagCFrames) end
		local now = os.clock()
		if now - last < 0.6 then return end
		last = now
		if State.updateWheelTags then pcall(State.updateWheelTags) end
		if State.equipped and not State.busy then
			pcall(applyBeamWanted)
		end
	end)
end)

-- 原版提示框（updateVisuals 行 355–386 + makeHintSB 行 428）：
--   给带 B1 / B2 / B3 标签、且属于自己的可绑块各挂一个「线框全关、只有面」的 SelectionBox，
--   三种标签三种颜色；没选中时 SurfaceTransparency = 1（完全看不见），
--   一旦这块被选中，就按它的类别色以 0.25 实心透出来 —— 这就是原版“选中块发光”的来源。
local HINT_COLOR = {
	B1 = Color3.fromRGB(155, 60, 172),
	B2 = Color3.fromRGB(173, 113, 53),
	B3 = Color3.fromRGB(163, 172, 62),
}
local HintSB = {}

local function refreshHints()
	for model, sb in pairs(HintSB) do
		if not model.Parent or not State.equipped then
			pcall(function() sb:Destroy() end)
			HintSB[model] = nil
		end
	end
	if not State.equipped then return end
	for tag, color in pairs(HINT_COLOR) do
		for _, m in ipairs(CollectionService:GetTagged(tag)) do
			if m and m:IsA("Model") and m.Parent then
				local model, _, mine = blockInfo(m)
				if model and mine then
					local sb = HintSB[model]
					if not sb then
						sb = Instance.new("SelectionBox")
						sb.Name = "WrenchProHint"
						sb.Adornee = model
						sb.LineThickness = 0
						sb.SurfaceTransparency = 1
						sb.Parent = model
						HintSB[model] = sb
					end
					sb.Color3 = color
					sb.SurfaceColor3 = color
					sb.SurfaceTransparency = State.sel[model] and 0.25 or 1
				end
			end
		end
	end
end

-- ------------------------- 轮胎朝向贴片清理 -------------------------
-- v1.43 起轮向统一走「轮子外侧贴片」；旧的 3D 悬浮牌只保留清理入口。
local FacingTag = {}



local function refreshFacing()
	-- v1.43：轮向统一走「轮子外侧贴片」，不再用 3D 悬浮牌，也不再走屏幕面板
	for model, tag in pairs(FacingTag) do
		pcall(function() tag:Destroy() end)
		FacingTag[model] = nil
	end
end

-- 选区一次拖动会连着改很多块，合并到一帧后只算一次
scheduleBeams = function()
	beamToken = beamToken + 1
	local tk = beamToken
	task.defer(function()
		if tk ~= beamToken then return end
		pcall(refreshBeams)
		pcall(refreshHints)
		pcall(refreshFacing)
		if State.updateWheelTags then pcall(State.updateWheelTags) end
	end)
end

-- ------------------------- 键位 -------------------------

local POOL = {
	"W", "S", "A", "D", "Q", "E", "F", "R", "T", "G", "Z", "X", "C", "V",
	"B", "H", "N", "M", "J", "K", "L", "U", "I", "O", "P", "Y",
	"Space", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine",
}

-- 常见动作的“物理直觉键”：四向控制不再是 A=前进 这种乱配
local DEFAULT_KEY = {
	Forward = "W", Backward = "S", Left = "A", Right = "D",
	Up = "E", Down = "Q",
}

local KEY_DISPLAY = {
	Space = "空格",
	LeftShift = "LShift",
	RightShift = "RShift",
	LeftControl = "LCtrl",
	RightControl = "RCtrl",
	Tab = "Tab",
	One = "1", Two = "2", Three = "3", Four = "4", Five = "5",
	Six = "6", Seven = "7", Eight = "8", Nine = "9", Zero = "0",
}

local function keyLabel(name)
	if not name then return "—" end
	if KEY_DISPLAY[name] then return KEY_DISPLAY[name] end
	return name
end

-- 动作名汉化（ActionName 是英文原值，提交时必须原样发，这里只换显示）
local ACTION_CN = {
	Forward = "前进", Backward = "后退", Left = "左转", Right = "右转",
	Up = "上升", Down = "下降", Roll = "横滚", Pitch = "俯仰", Yaw = "偏航",
	Activate = "激活", Fire = "开火", Shoot = "射击", Throttle = "油门",
	Brake = "刹车", Jump = "跳跃", Boost = "加速", Honk = "鸣笛",
	Lights = "灯光", Toggle = "切换", Open = "打开", Close = "关闭",
	LeftTurn = "左转", RightTurn = "右转", Start = "启动", Stop = "停止",
}

local function actionLabel(a)
	local cn = ACTION_CN[a]
	if cn then return cn end
	return a
end

-- 日志 / 提示里带上原值，方便对着反编译文件核对
local function actionLabelFull(a)
	local cn = ACTION_CN[a]
	if cn then return cn .. "（" .. a .. "）" end
	return a
end

local function slotName(action)
	-- 属性名只能用字母数字下划线；带长度尾巴，避免中文动作名折叠后撞车
	return "WPk_" .. (string.gsub(action, "[^%w]", "_")) .. "_" .. tostring(#action)
end

local function manualSlot(action)
	return "WPm_" .. (string.gsub(action, "[^%w]", "_")) .. "_" .. tostring(#action)
end

-- 用户亲手按过 / 点胶囊改过的键，打上标记：自动分配不再覆盖它
local function markManual(action)
	pcall(function() LP:SetAttribute(manualSlot(action), true) end)
	State.keysRev = (State.keysRev or 0) + 1
end

local function isManual(action)
	local ok, v = pcall(function() return LP:GetAttribute(manualSlot(action)) end)
	return ok and v == true
end

local function loadKey(action)
	local ok, v = pcall(function()
		return LP:GetAttribute(slotName(action))
	end)
	if ok and type(v) == "string" then return v end
	return nil
end

local function saveKey(action, name, manual)
	pcall(function()
		LP:SetAttribute(slotName(action), name)
	end)
	if manual then
		markManual(action)
		-- 手动改过键 = 这次提交要把键位真正写进服务端，不能被“已全连”挡掉
		State.keysDirty = true
	end
end

-- v1.64：每次脚本启动清掉上一轮保存的动作键位和手动标记。
-- 之前 KeyMap / 玩家属性会把上一次的键位带进新一场，面板一打开就是旧动作组旧键；
-- 现在启动即重置，下一次框选从默认 W/S/A/D 重新排。
function State.resetSavedKeys()
	local ok, attrs = pcall(function() return LP:GetAttributes() end)
	if ok and type(attrs) == "table" then
		for name in pairs(attrs) do
			local prefix = string.sub(tostring(name), 1, 4)
			if prefix == "WPk_" or prefix == "WPm_" then
				pcall(function() LP:SetAttribute(name, nil) end)
			end
		end
	end
	for name in pairs(KeyMap) do KeyMap[name] = nil end
	State.keysDirty = false
	State.keysRev = (State.keysRev or 0) + 1
	State.sig = nil
	State.sigBuilt = false
end

local function validKey(name)
	if not name then return false end
	local ok, item = pcall(function() return Enum.KeyCode[name] end)
	return ok and item ~= nil
end

local function keyValue(name)
	local ok, item = pcall(function() return Enum.KeyCode[name] end)
	if ok and item then return item.Value end
	return nil
end

-- 一个 Bind 节点的 DefaultInputKeyCode 可能不止一个：键盘值 + 手柄值。
-- 只看 FindFirstChild 的第一个会把“键盘键已经改了、但手柄值排在前面”误判成没落地。
-- 这里返回节点下所有能读到的键值；核对时任一值等于本次发的键就算落地。
State.nodeKeyCodes = function(node)
	local out = {}
	if not node then return out end
	local function addValue(v)
		if typeof(v) == "EnumItem" then v = v.Value end
		if type(v) == "string" then v = keyValue(v) end
		v = tonumber(v) or v
		if v ~= nil then table.insert(out, v) end
	end
	local ok, children = pcall(function() return node:GetChildren() end)
	if ok then
		for _, ch in ipairs(children) do
			if ch:IsA("ValueBase") and ch.Name == "DefaultInputKeyCode" then
				local okv, v = pcall(function() return ch.Value end)
				if okv then addValue(v) end
			end
		end
	end
	if #out > 0 then return out end
	-- 兜底：同一动作的键值也可能挂在更深一层。把所有后代里的
	-- DefaultInputKeyCode 都收集起来，不能只拿 FindFirstChild 的第一个。
	local okd, descendants = pcall(function() return node:GetDescendants() end)
	if okd then
		for _, ch in ipairs(descendants) do
			if ch:IsA("ValueBase") and ch.Name == "DefaultInputKeyCode" then
				local okv, v = pcall(function() return ch.Value end)
				if okv then addValue(v) end
			end
		end
	end
	if #out > 0 then return out end
	if node:IsA("IntValue") then
		local okn, v = pcall(function() return node.Value end)
		if okn and v ~= nil then table.insert(out, v) end
	else
		local oka, attr = pcall(function() return node:GetAttribute("DefaultInputKeyCode") end)
		if oka and attr ~= nil then addValue(attr) end
	end
	return out
end

local function assignAutoKeys(order, groups)
	-- 基线优先取「已经持久化的键位」；没有持久化值时，再读目标 Bind 节点里
	-- 服务端已经保存的 DefaultInputKeyCode。不能拿本次刚算出来的 KeyMap 当基线：
	-- 否则脚本刚加载时 KeyMap 是空表，第一次自动连接会把整辆车误判成“改键 = 是”，
	-- 先逐方向解绑全车再重连，既慢又容易把反向线弄丢。
	local beforeName, beforeCodes = {}, {}
	for _, a in ipairs(order) do
		local stored = loadKey(a)
		beforeName[a] = stored
		if not stored and groups and groups[a] then
			local codes = {}
			for _, node in ipairs(groups[a]) do
				for _, code in ipairs(State.nodeKeyCodes(node)) do
					table.insert(codes, code)
				end
			end
			if #codes > 0 then beforeCodes[a] = codes end
		end
	end

	-- 手动键优先占位；自动键遇到同一个键必须让位，避免两个动作共用一把键。
	local used = {}
	for _, a in ipairs(order) do
		if isManual(a) then
			local k = KeyMap[a]
			if not (k and validKey(k)) then k = loadKey(a) end
			if k and validKey(k) then
				KeyMap[a] = k
				used[k] = true
			end
		end
	end
	for _, a in ipairs(order) do
		if not isManual(a) then
			local k0 = KeyMap[a]
			if k0 and validKey(k0) then
				if used[k0] then
					KeyMap[a] = nil
				else
					used[k0] = true
				end
			end
		end
	end

	-- 2) 常见动作给语义键：Forward=W / Backward=S / Left=A / Right=D
	local pending = {}
	for _, a in ipairs(order) do
		if not KeyMap[a] then
			local d = DEFAULT_KEY[a]
			if d and validKey(d) and not used[d] then
				KeyMap[a] = d
				used[d] = true
			else
				table.insert(pending, a)
			end
		end
	end

	-- 3) 其余沿用上次的（不冲突才用），最后才从池里补
	for _, a in ipairs(pending) do
		local k = loadKey(a)
		if k and validKey(k) and not used[k] then
			KeyMap[a] = k
			used[k] = true
		end
	end
	for _, a in ipairs(pending) do
		if not KeyMap[a] then
			local picked = nil
			for _, k in ipairs(POOL) do
				if not used[k] and validKey(k) then
					picked = k
					break
				end
			end
			if not picked then picked = "W" end
			KeyMap[a] = picked
			used[picked] = true
			saveKey(a, picked)
		end
	end
	-- 自动键位也要落盘：不保存的话，下次执行脚本又拿不到基线，
	-- 同一辆车会再次被判成“改键 = 是”，重演首连全车解绑。
	for _, a in ipairs(order) do
		if not isManual(a) and KeyMap[a] and validKey(KeyMap[a]) then
			saveKey(a, KeyMap[a])
		end
	end
	for _, a in ipairs(order) do
		local sent = keyValue(KeyMap[a])
		if beforeName[a] then
			if beforeName[a] ~= KeyMap[a] then return true end
		elseif beforeCodes[a] then
			-- 同一个动作在一组里有多个 Bind 节点：只要其中任一节点已经是本次要发的键，
			-- 就说明这组键位没被整体改掉，不能因为“第一个节点恰好不同”就拆全车。
			local matched = false
			for _, code in ipairs(beforeCodes[a]) do
				if code == sent then matched = true; break end
			end
			if not matched then return true end
		elseif KeyMap[a] ~= nil then
			-- 既没有存档、也读不到节点值：第一次确实要写，按 dirty 处理
			return true
		end
	end
	return false
end

-- ------------------------- 反馈层 · Toast -------------------------
-- 新的提示条：顶部堆叠、按内容自动算高、底边一根随 hold 时间排空的进度线。
-- 动效只做三件事：上浮 + 淡入 + 轻微放大；退出反向，不抢视线。

local TOAST_COLOR = {
	ok = PAL.ok, warn = PAL.warn, danger = PAL.danger, accent = PAL.accent,
}

local EASE_IN = TweenInfo.new(0.16, Enum.EasingStyle.Sine, Enum.EasingDirection.In)
local EASE_POP = TweenInfo.new(0.34, Enum.EasingStyle.Back, Enum.EasingDirection.Out)

local function toastWidth()
	local cam = curCam()
	local vp = cam and cam.ViewportSize or Vector2.new(1280, 720)
	return math.clamp(vp.X - 32, 180, 360)
end

-- 收集一根 toast 里所有能淡入淡出的属性，并记住它们原本的值
local function toastFadeList(root)
	local out = {}
	for _, d in ipairs(root:GetDescendants()) do
		if d:IsA("TextLabel") or d:IsA("TextButton") then
			out[#out + 1] = { d, "TextTransparency", d.TextTransparency }
		elseif d:IsA("Frame") then
			out[#out + 1] = { d, "BackgroundTransparency", d.BackgroundTransparency }
		elseif d:IsA("UIStroke") then
			out[#out + 1] = { d, "Transparency", d.Transparency }
		end
	end
	return out
end

local function toast(msg, hold, kind)
	msg = tostring(msg or "")
	if not (State.gui and State.toastHost) then
		warn("[WrenchPro] " .. msg)
		return
	end
	if State.gui.Enabled == false then
		-- 启动阶段（还没装备、也不是正在退场）如果 GUI 是关的，
		-- 短暂打开一个只显示 toast 的窗口，让“扳手不在了”能在游戏里看见，而不是只有 F9。
		if State.equipped or State.unequipping then
			warn("[WrenchPro] " .. msg)
			return
		end
		State.startupToastToken = (State.startupToastToken or 0) + 1
		local token = State.startupToastToken
		local dockWas = State.dock and State.dock.Visible
		local miniWas = State.mini and State.mini.Visible
		if State.dock then State.dock.Visible = false end
		if State.mini then State.mini.Visible = false end
		if State.uiFade then State.uiFade.GroupTransparency = 0 end
		State.gui.Enabled = true
		task.delay(5, function()
			if State.startupToastToken ~= token then return end
			if State.equipped or State.unequipping then return end
			if State.dock then State.dock.Visible = dockWas end
			if State.mini then State.mini.Visible = miniWas end
			if State.gui then State.gui.Enabled = false end
		end)
	end

	local col = TOAST_COLOR[kind or ""] or PAL.sub
	local w = toastWidth()
	local textW = w - 54
	local measured = TextService:GetTextSize(msg, 12, Enum.Font.Gotham, Vector2.new(textW, 1000))
	local h = math.clamp(measured.Y + 24, 46, 132)

	-- 最多同时两条：触摸端 dock 在屏幕中间，三条长文案会顶到 dock 底部按钮。
	State.toasts = State.toasts or {}
	if #State.toasts >= 2 then
		local old = table.remove(State.toasts, 1)
		if old then pcall(function() old:Destroy() end) end
	end

	State.toastHost.Size = UDim2.new(0, w, 0, 0)
	State.toastHost.Visible = true

	State.toastSeq = (State.toastSeq or 0) + 1
	local t = mk("Frame", {
		Name = "Toast",
		Size = UDim2.new(0, w, 0, h),
		BackgroundColor3 = PAL.void,
		BackgroundTransparency = 0.05,
		BorderSizePixel = 0,
		ClipsDescendants = true,
		LayoutOrder = State.toastSeq,
		ZIndex = 40,
	}, State.toastHost)
	corner(t, 12)
	stroke(t, PAL.line, 0.86, 1)

	mk("Frame", {
		Name = "KindBar",
		Size = UDim2.new(0, 3, 1, 0),
		BackgroundColor3 = col,
		BorderSizePixel = 0,
		ZIndex = 41,
	}, t)

	local dot = mk("Frame", {
		Name = "Diamond",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.new(0, 17, 0.5, -1),
		Size = UDim2.new(0, 7, 0, 7),
		BackgroundColor3 = col,
		BorderSizePixel = 0,
		Rotation = 45,
		ZIndex = 41,
	}, t)
	corner(dot, 1)

	mk("TextLabel", {
		Name = "Msg",
		Position = UDim2.new(0, 34, 0, 4),
		Size = UDim2.new(1, -52, 1, -8),
		BackgroundTransparency = 1,
		Font = Enum.Font.Gotham,
		TextSize = 12,
		TextColor3 = PAL.text,
		TextWrapped = true,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Center,
		Text = msg,
		ZIndex = 41,
	}, t)

	mk("Frame", {
		Name = "Track",
		Position = UDim2.new(0, 16, 1, -2),
		Size = UDim2.new(0, w - 32, 0, 2),
		BackgroundColor3 = PAL.line,
		BackgroundTransparency = 0.92,
		BorderSizePixel = 0,
		ZIndex = 41,
	}, t)

	local prog = mk("Frame", {
		Name = "Progress",
		Position = UDim2.new(0, 16, 1, -2),
		Size = UDim2.new(0, w - 32, 0, 2),
		BackgroundColor3 = col,
		BackgroundTransparency = 0.1,
		BorderSizePixel = 0,
		ZIndex = 42,
	}, t)

	local sc = mk("UIScale", { Scale = 0.94 }, t)

	local list = toastFadeList(t)
	for _, r in ipairs(list) do
		r[1][r[2]] = 1
	end
	task.defer(function()
		if not t.Parent then return end
		for i, r in ipairs(list) do
			local base = r[3]
			task.delay(i * 0.006, function()
				if r[1].Parent then
					tw(r[1], { [r[2]] = base }, EASE_SNAP)
				end
			end)
		end
		tw(sc, { Scale = 1 }, EASE_POP)
	end)

	local dead = false
	local function dismiss()
		if dead then return end
		dead = true
		for i, r in ipairs(list) do
			task.delay(i * 0.004, function()
				if r[1].Parent then
					tw(r[1], { [r[2]] = 1 }, EASE_IN)
				end
			end)
		end
		tw(sc, { Scale = 0.97 }, EASE_IN)
		for i, item in ipairs(State.toasts) do
			if item == t then
				table.remove(State.toasts, i)
				break
			end
		end
		task.delay(0.2, function()
			pcall(function() t:Destroy() end)
			if State.toastHost and #(State.toasts or {}) == 0 then
				State.toastHost.Visible = false
			end
		end)
	end

	table.insert(State.toasts, t)
	tw(prog, { Size = UDim2.new(0, 0, 0, 2) }, TweenInfo.new(hold or 2.2, Enum.EasingStyle.Linear, Enum.EasingDirection.Out))
	task.delay(hold or 2.2, dismiss)
end

-- ------------------------- 改键 · 桌面按键捕获 -------------------------

local function promptPulse(on)
	if State.promptPulse then
		pcall(function() State.promptPulse:Cancel() end)
		State.promptPulse = nil
	end
	local line = State.promptLine
	if not line then return end
	if not on then
		line.BackgroundTransparency = 0.85
		return
	end
	line.BackgroundTransparency = 0.25
	State.promptPulse = TweenService:Create(line,
		TweenInfo.new(1.4, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
		{ BackgroundTransparency = 0.9 })
	State.promptPulse:Play()
end

local function showPrompt(action, sub)
	local host = State.promptHost
	if not host then return end
	State.promptToken = (State.promptToken or 0) + 1

	host.Visible = true
	host.BackgroundTransparency = 1
	tw(host, { BackgroundTransparency = 0.58 }, EASE_SNAP)

	if State.promptTitle then
		State.promptTitle.Text = "改键 · " .. actionLabel(action)
	end
	if State.promptSub then
		State.promptSub.Text = tostring(action or "") .. " · 按下键盘或手柄按键 · Esc 取消"
	end
	if State.promptKeyLabel then
		State.promptKeyLabel.Text = "…"
		State.promptKeyLabel.TextColor3 = PAL.faint
		State.promptKeyLabel.TextSize = 20
	end
	if State.promptKeyCap then
		State.promptKeyCap.BackgroundColor3 = PAL.row
		if State.promptKeyStroke then State.promptKeyStroke.Color = PAL.line end
	end
	if State.promptScale then State.promptScale.Scale = 1 end
	if State.promptCardScale then
		State.promptCardScale.Scale = 0.965
		tw(State.promptCardScale, { Scale = 1 }, EASE_BACK)
	end
	if State.promptCard then
		State.promptCard.Position = UDim2.new(0.5, 0, 0.5, 8)
		tw(State.promptCard, { Position = UDim2.new(0.5, 0, 0.5, 0) }, EASE_BACK)
	end
	promptPulse(true)
end

local function hidePrompt()
	local host = State.promptHost
	if not host then return end
	local token = State.promptToken
	promptPulse(false)
	if State.promptCard then
		tw(State.promptCard, { Position = UDim2.new(0.5, 0, 0.5, 6) }, EASE_SOFT)
	end
	tw(host, { BackgroundTransparency = 1 }, EASE_IN)
	-- 只按 token 判断：tween 是否走完不能信，否则漏一次会把全屏暗幕永久留在上面
	task.delay(0.2, function()
		if token ~= State.promptToken then return end
		host.Visible = false
	end)
end

local function promptKey(action, cb)
	if State.promptConn then
		pcall(function() State.promptConn:Disconnect() end)
		State.promptConn = nil
	end
	State.prompting = true
	showPrompt(action, action)
	-- showPrompt 内部会把 token 递增一次；这里取递增后的值，否则 finish 永远对不上
	local token = State.promptToken

	local conn
	local finished = false

	local function finish(codeName)
		if finished then return end
		finished = true
		local mine = conn
		conn = nil
		if mine then pcall(function() mine:Disconnect() end) end
		if State.promptConn == mine then State.promptConn = nil end
		if token ~= State.promptToken then return end
		State.promptCancel = nil

		if codeName then
			-- 按下的一瞬间先把键帽点亮，再收面板；0.14 秒足够看清
			if State.promptKeyLabel then
				State.promptKeyLabel.Text = keyLabel(codeName)
				State.promptKeyLabel.TextColor3 = Color3.fromRGB(6, 18, 26)
				State.promptKeyLabel.TextSize = 22
			end
			if State.promptKeyCap then
				State.promptKeyCap.BackgroundColor3 = PAL.accent2
				if State.promptKeyStroke then State.promptKeyStroke.Color = PAL.accent2 end
			end
			if State.promptScale then
				State.promptScale.Scale = 1.14
				local info = TweenInfo.new(0.24, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
				tw(State.promptScale, { Scale = 1 }, info)
			end
			task.delay(0.14, function()
				if token ~= State.promptToken then return end
				State.prompting = false
				hidePrompt()
				local ok, err = pcall(cb, codeName)
				if not ok then
					State.manualLock = nil
					warn("[WrenchPro] 按键回调出错：" .. tostring(err))
					toast("按键没有生效：" .. tostring(err), 3.5, "danger")
					refreshUi()
				end
			end)
		else
			State.prompting = false
			hidePrompt()
			if cb then pcall(cb, nil) end
		end
	end

	State.promptCancel = function()
		finish(nil)
	end

	conn = UIS.InputBegan:Connect(function(input, gp)
		if gp then return end
		if finished then return end
		if input.KeyCode == Enum.KeyCode.Escape then
			finish(nil)
			return
		end
		if input.UserInputType == Enum.UserInputType.Keyboard
			or input.UserInputType == Enum.UserInputType.Gamepad1 then
			if input.KeyCode ~= Enum.KeyCode.Unknown then
				finish(input.KeyCode.Name)
			end
		end
	end)
	State.promptConn = conn
end

-- ------------------------- 改键 · 手机 / 平板输入法 -------------------------
-- 点动作行 → 顶部弹出小卡：输入框自动抢焦点弹系统键盘；
-- 下面再给一排常用键帽，中文输入法打不出字母时直接点，绕开输入法。

local DIGIT_KEY = {
	["0"] = "Zero", ["1"] = "One", ["2"] = "Two", ["3"] = "Three", ["4"] = "Four",
	["5"] = "Five", ["6"] = "Six", ["7"] = "Seven", ["8"] = "Eight", ["9"] = "Nine",
}

local SPACE_WORDS = { space = true, spc = true, ["空格"] = true }

-- 只认“最后打的那个字符”，前面误触的多余字符自动丢掉
local function parseTypedKey(text)
	local s = string.lower(text or "")
	s = string.gsub(s, "^%s*(.-)%s*$", "%1")
	if s == "" then return nil end
	if SPACE_WORDS[s] then return "Space" end
	local last = string.sub(s, -1)
	if last == " " then return "Space" end
	if last >= "a" and last <= "z" then return string.upper(last) end
	if DIGIT_KEY[last] then return DIGIT_KEY[last] end
	return nil
end

local function closeKeyInput()
	State.pickerCb = nil
	if State.picker then State.picker.Visible = false end
	pcall(function()
		if State.pickerInput then State.pickerInput:ReleaseFocus() end
	end)
end

local function ensureKeyInput()
	if State.picker and State.picker.Parent then return State.picker end
	if not State.root then return nil end

	local cardW = 304
	local cardH = 236

	local backdrop = mk("TextButton", {
		Name = "KeyPicker",
		Size = UDim2.new(1, 0, 1, 0),
		BackgroundColor3 = Color3.new(0, 0, 0),
		BackgroundTransparency = 0.58,
		BorderSizePixel = 0,
		Text = "",
		AutoButtonColor = false,
		Visible = false,
		ZIndex = 60,
	}, State.root)
	State.picker = backdrop

	local card = mk("TextButton", {
		Name = "Card",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 14),
		Size = UDim2.new(0, cardW, 0, cardH),
		BackgroundColor3 = Color3.new(1, 1, 1),
		BackgroundTransparency = 0.02,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Text = "",
		ZIndex = 61,
	}, backdrop)
	State.pickerCard = card
	corner(card, 16)
	stroke(card, PAL.line, 0.84, 1)
	grad(card, ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(17, 19, 24)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(11, 13, 17)),
	}), 90)

	local sc = mk("UIScale", { Scale = 1 }, card)
	State.pickerScale = sc

	State.pickerTitle = mk("TextLabel", {
		Name = "Title",
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 16, 0, 10),
		Size = UDim2.new(0, 200, 0, 18),
		Font = Enum.Font.GothamBold,
		TextSize = 12,
		TextColor3 = PAL.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "改键",
		TextTruncate = Enum.TextTruncate.AtEnd,
		ZIndex = 62,
	}, card)

	local chip = mk("Frame", {
		Name = "Now",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -16, 0, 8),
		Size = UDim2.new(0, 36, 0, 24),
		BackgroundColor3 = Color3.fromRGB(26, 30, 38),
		BorderSizePixel = 0,
		ZIndex = 62,
	}, card)
	corner(chip, 7)
	stroke(chip, PAL.accent, 0.55, 1)
	State.pickerChip = mk("TextLabel", {
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 1, 0),
		Font = Enum.Font.GothamBold,
		TextSize = 11,
		TextColor3 = PAL.accent,
		Text = "—",
		TextTruncate = Enum.TextTruncate.AtEnd,
		ZIndex = 63,
	}, chip)

	mk("TextLabel", {
		Name = "Hint",
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 16, 0, 32),
		Size = UDim2.new(0, cardW - 32, 0, 14),
		Font = Enum.Font.Gotham,
		TextSize = 9,
		TextColor3 = PAL.faint,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "输入一个字符，或直接点下面的键",
		ZIndex = 62,
	}, card)

	State.pickerInput = mk("TextBox", {
		Name = "Input",
		Position = UDim2.new(0, 16, 0, 50),
		Size = UDim2.new(0, cardW - 32, 0, 38),
		BackgroundColor3 = Color3.fromRGB(18, 22, 29),
		BackgroundTransparency = 0,
		BorderSizePixel = 0,
		Font = Enum.Font.GothamMedium,
		TextSize = 13,
		TextColor3 = PAL.text,
		TextXAlignment = Enum.TextXAlignment.Center,
		PlaceholderText = "点这里弹出键盘",
		PlaceholderColor3 = PAL.faint,
		Text = "",
		ClearTextOnFocus = false,
		ZIndex = 62,
	}, card)
	corner(State.pickerInput, 8)
	stroke(State.pickerInput, PAL.line, 0.9, 1)

	State.pickerStatus = mk("TextLabel", {
		Name = "Status",
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 16, 0, 92),
		Size = UDim2.new(0, cardW - 32, 0, 14),
		Font = Enum.Font.Gotham,
		TextSize = 9,
		TextColor3 = PAL.faint,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "",
		ZIndex = 62,
	}, card)

	local function commitKey(name)
		local cb = State.pickerCb
		if not cb then return end
		if State.pickerStatus then
			State.pickerStatus.Text = "已选 " .. keyLabel(name)
			State.pickerStatus.TextColor3 = PAL.ok
		end
		closeKeyInput()
		cb(name)
	end

	-- 常用键帽：手机中文输入法打不出字母时的兜底，点一下就生效
	local GRID_KEYS = {
		"W", "S", "A", "D", "Q", "E",
		"F", "R", "T", "G", "Z", "X",
		"C", "V", "B", "Space", "One", "Two",
	}
	for i, keyName in ipairs(GRID_KEYS) do
		local col = (i - 1) % 6
		local row = math.floor((i - 1) / 6)
		local btn = mk("TextButton", {
			Name = "Key_" .. keyName,
			Position = UDim2.new(0, 19 + col * 45, 0, 108 + row * 30),
			Size = UDim2.new(0, 41, 0, 26),
			BackgroundColor3 = Color3.fromRGB(26, 30, 38),
			BorderSizePixel = 0,
			AutoButtonColor = false,
			Font = Enum.Font.Code,
			TextSize = 11,
			TextColor3 = PAL.sub,
			Text = (keyName == "Space" and "空格") or (KEY_DISPLAY[keyName] or keyName),
			ZIndex = 62,
		}, card)
		corner(btn, 7)
		stroke(btn, PAL.line, 0.92, 1)
		local k = keyName
		btn.Activated:Connect(function()
			if validKey(k) then
				commitKey(k)
			elseif State.pickerStatus then
				State.pickerStatus.Text = "游戏里没有这个键，换一个"
				State.pickerStatus.TextColor3 = PAL.warn
			end
		end)
	end

	local cancel = mk("TextButton", {
		Name = "Cancel",
		Position = UDim2.new(0, 16, 0, 200),
		Size = UDim2.new(0, cardW - 32, 0, 26),
		BackgroundColor3 = Color3.fromRGB(255, 255, 255),
		BackgroundTransparency = 0.95,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Font = Enum.Font.GothamBold,
		TextSize = 9,
		TextColor3 = PAL.faint,
		Text = "取消",
		ZIndex = 62,
	}, card)
	corner(cancel, 8)

	backdrop.Activated:Connect(function()
		local cb = State.pickerCb
		closeKeyInput()
		if cb then cb(nil) end
	end)
	cancel.Activated:Connect(function()
		local cb = State.pickerCb
		closeKeyInput()
		if cb then cb(nil) end
	end)

	-- 输入法每打一个字就会触发一次 Text 变化
	local applying = false
	State.pickerInput:GetPropertyChangedSignal("Text"):Connect(function()
		if applying then return end
		if not (State.picker and State.picker.Visible) or not State.pickerCb then return end
		local raw = State.pickerInput.Text or ""
		local name = parseTypedKey(raw)
		if not name then
			if raw ~= "" then
				local shown = string.sub(raw, -6)
				State.pickerStatus.Text = "认不出「" .. shown .. "」→ 换一个（A–Z / 0–9 / 空格）"
				State.pickerStatus.TextColor3 = PAL.warn
				applying = true
				State.pickerInput.Text = ""
				applying = false
			end
			return
		end
		if not validKey(name) then
			State.pickerStatus.Text = "游戏里没有这个键，换一个"
			State.pickerStatus.TextColor3 = PAL.warn
			applying = true
			State.pickerInput.Text = ""
			applying = false
			return
		end
		commitKey(name)
	end)

	return backdrop
end

local function openKeyInput(action, cb)
	local picker = ensureKeyInput()
	if not picker then
		if cb then cb(nil) end
		return
	end

	State.pickerCb = cb
	State.pickerAction = action

	if State.pickerTitle then
		State.pickerTitle.Text = "改键 · " .. actionLabel(action)
	end
	if State.pickerChip then
		State.pickerChip.Text = keyLabel(KeyMap[action])
	end
	if State.pickerStatus then
		State.pickerStatus.Text = "现在：" .. keyLabel(KeyMap[action])
		State.pickerStatus.TextColor3 = PAL.faint
	end
	if State.pickerInput then
		State.pickerInput.Text = ""
	end

	picker.Visible = true
	picker.BackgroundTransparency = 1
	tw(picker, { BackgroundTransparency = 0.58 }, EASE_SNAP)
	if State.pickerCard then
		State.pickerCard.Position = UDim2.new(0.5, 0, 0, 22)
		tw(State.pickerCard, { Position = UDim2.new(0.5, 0, 0, 14) }, EASE_BACK)
		if State.pickerScale then
			State.pickerScale.Scale = 0.97
			tw(State.pickerScale, { Scale = 1 }, EASE_BACK)
		end
	end

	-- 直接抢焦点，手机系统键盘才会弹出来
	task.defer(function()
		pcall(function()
			if State.pickerInput and State.picker and State.picker.Visible then
				State.pickerInput:CaptureFocus()
			end
		end)
	end)
end
-- 手动改键最后一步的提交要挂一次“忙碌”锁：
-- 不然面板在这 3 秒（可能还要等逐方向解绑）里还能再点一次「连接」，变成两次提交。
local function withBusy(kind, fn)
	if State.busy then return false end
	if State.manualLock and kind ~= "connect" then return false end
	State.submitId = (State.submitId or 0) + 1
	local sid = State.submitId
	State.submitRunning = true
	State.submitKind = kind
	State.manualLock = true
	local token
	if setBusy then
		setBusy(kind)
		token = State.busyToken
	end

	-- 手动逐键的最后一步也必须有 watchdog：RF 不返回时不能把 manualLock 焊死。
	task.delay(18, function()
		if State.submitId ~= sid or not State.submitRunning then return end
		State.busyToken = (State.busyToken or 0) + 1
		State.busy = nil
		State.manualLock = nil
		State.submitRunning = false
		State.submitKind = nil
		refreshUi()
		toast("提交等太久了，按钮和输入先放开；如果游戏里已经连上就别再点", 4, "warn")
	end)

	local ok, err = pcall(fn)
	if State.submitId == sid then
		State.submitRunning = false
		State.submitKind = nil
		if State.busy == kind then
			State.busy = nil
			refreshUi()
		end
	end
	if setBusy and (not token or State.busyToken == token) then setBusy(nil) end
	if not ok then
		warn("[WrenchPro] 提交回调出错：" .. tostring(err))
		toast("内部错误：" .. tostring(err), 3.5, "danger")
	end
	return ok
end

-- ------------------------- 提交 -------------------------

-- 键位到底被服务端存在哪：控制器属性里 0 个说明不在这里，
-- 那就把「块 → Bind 节点 → PPart」整条链的属性/值子对象都打出来，一次看全。
local function attrText(inst)
	local ok, list = pcall(function() return inst:GetAttributes() end)
	if not ok then return "读取失败（客户端不支持）" end
	if not list then return "不支持" end
	if #list == 0 then return "空" end
	local out = {}
	for _, a in ipairs(list) do
		out[#out + 1] = a .. "=" .. tostring(inst:GetAttribute(a))
	end
	return table.concat(out, ", ")
end

local function valueKidsText(inst, limit)
	local out, n = {}, 0
	for _, ch in ipairs(inst:GetChildren()) do
		if ch:IsA("ValueBase") then
			n = n + 1
			if n <= limit then
				out[#out + 1] = ch.ClassName .. ":" .. ch.Name .. "=" .. tostring(ch.Value)
			end
		end
	end
	if n == 0 then return "无" end
	if n > limit then out[#out + 1] = "…另 " .. tostring(n - limit) .. " 个" end
	return table.concat(out, ", ")
end

local function probeKeys(controller, groups, order, keymap)
	logv("[WrenchPro] 键位探针：找服务端把键位存在哪")
	local sent = {}
	for _, a in ipairs(order) do
		sent[#sent + 1] = a .. "=" .. tostring(KeyMap[a]) .. "(" .. tostring(keymap[a]) .. ")"
	end
	logv("[WrenchPro] 本次键位表：" .. table.concat(sent, ", "))
	logv("[WrenchPro] 控制器 " .. tostring(controller.Name) .. " 属性：" .. attrText(controller))
	logv("[WrenchPro] 控制器 值子对象：" .. valueKidsText(controller, 12))
	local shown = 0
	for _, a in ipairs(order) do
		local list = groups[a]
		local node = list and list[1]
		if node and node.Parent then
			shown = shown + 1
			if shown <= 4 then
				local p = node.Parent
				logv("[WrenchPro] 块「" .. tostring(p.Name) .. "」· 绑定节点 " .. tostring(node.Name)
					.. " 属性：" .. attrText(node) .. " · 值子对象：" .. valueKidsText(node, 8))
				local pp = p:FindFirstChild("PPart")
				if pp then
					logv("[WrenchPro]   PPart 属性：" .. attrText(pp) .. " · 值子对象：" .. valueKidsText(pp, 10))
				end
			end
		end
	end
end

local function stillBound(controller, set)
	-- v1.63：Beam 和 ControllerRef 任意一个还在，都算「没解干净」。
	-- 服务端是否把下一发当成新建绑定，看的是它自己的绑定状态；只清 Beam
	-- 时 ControllerRef 仍然指向控制器，第三参键位表就会被当成已连好的空表。
	local left = 0
	pcall(function()
		for blk in pairs(set) do
			local linked = false
			for _, d in ipairs(controller:GetChildren()) do
				if d:IsA("Beam") and d.Attachment1 and d.Attachment1.Parent
					and ownerModel(d.Attachment1.Parent) == blk then
					linked = true
					break
				end
			end
			if not linked then
				local cref = controllerRefOf(blk)
				if cref and cref.Value == controller then linked = true end
			end
			if linked then left = left + 1 end
		end
	end)
	return left
end

local function statusHint()
	local c = pickController()
	if not c then return "先框选一个驾驶座（SeatInput）当控制器" end
	if not isSeatTagged(c) then return "只有驾驶座可以改键位，当前控制器不是座位" end
	if selectedCount() <= 1 then return "再框选要连的方块" end
	return "点「连接」一次挂上"
end

local function pathOf(inst)
	local ok, full = pcall(function() return inst:GetFullName() end)
	if ok and type(full) == "string" then return full end
	return tostring(inst)
end

-- 服务端只认「装备在手上」的扳手：
-- 扳手还在背包里就发请求，会走进服务端脚本的背包兜底分支，那里对 Backpack 实例取了长度（#Backpack），
-- 报的就是 attempt to get length of a Instance value。所以发送前先把扳手拿回手上。
local function ensureToolInHand()
	local tool = State.tool
	if not tool or not tool.Parent then
		toast("扳手不在了：先装备 BindTool", 3, "warn")
		return nil
	end
	local char = LP.Character
	if char and tool.Parent == char then return tool end
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if hum then
		pcall(function() hum:EquipTool(tool) end)
		for _ = 1, 12 do
			task.wait(0.05)
			if tool.Parent == char then return tool end
		end
	end
	toast("扳手不在手上，装备好再点「连接」", 3.2, "warn")
	return nil
end

local function commitBind(controller, groups, order, noKeys)
	local tool = ensureToolInHand()
	if not tool then return end
	local rf = tool:FindFirstChild("RF")
	if not rf then
		toast("扳手里没有 RF，版本不匹配", 3, "danger")
		return
	end

	local keymap = {}
	local keyActions = {}
	local missing = nil
	if not noKeys then
		local seat = isSeatTagged(controller)
		for _, a in ipairs(order) do
			-- v1.64：驾驶座下面的轮子、伺服、活塞、门 / 灯都属于可改键目标。
			-- 动作名已经在 collectGroups 里按目标类型翻译好；这里不再按 fblr 过滤，
			-- 否则伺服 / 活塞会被 v1.63 的“只改轮子”提示挡在外面。
			local eligible = (not seat) or #(groups[a] or {}) > 0
			if eligible then
				-- 面板值万一没同步到这里，就先从属性里捞回来，别用默认键顶上
				if not validKey(KeyMap[a]) then
					local stored = loadKey(a)
					if stored and validKey(stored) then KeyMap[a] = stored end
				end
				local k = keyValue(KeyMap[a])
				if not k then
					missing = a
					break
				end
				keymap[a] = k
				table.insert(keyActions, a)
			end
		end
	end
	if missing then
		toast("动作「" .. actionLabelFull(missing) .. "」还没有键位", 3, "warn")
		return
	end
	if (not noKeys) and State.keysDirty and #keyActions == 0 then
		toast("驾驶座没有可改键的目标方块", 4, "warn")
		return
	end

	local linked = allConnected(groups, controller)
	local wroteKeys = (not noKeys) and State.keysDirty and #keyActions > 0
	if wroteKeys and linked then
		-- 服务端只在“还没全连”时才写键位；已经连好再提交，键位改动会被它忽略
		-- （你遇到的就是：面板设成 Q，游戏里还是旧的 F）。
		-- 所以手动改过键后的这次提交，故意把“已全连”标成 false，逼服务端重写一遍。
		linked = false
	end
	-- v1.63：第 5 个参数按独立建造脚本 / ReSwift 的 rebind 路径发 true。
	-- 原版 active() 的桌面驾驶座 false 是「首次手动绑」的分支；我们现在是
	-- 先 UnbindRF 再全新绑定，必须走同一套 rebind 参数，否则服务端不读键位表。
	local isSwitch = (not isSeatTagged(controller)) or mobile()
	if wroteKeys then isSwitch = true end

	local total = 0
	for _, list in pairs(groups) do
		total = total + #list
	end

	logv(string.format("[WrenchPro] 提交 → 工具=%s（%s）· 起点=%s · 动作 %d 个 · Bind %d 处 · 全连=%s · 开关=%s · 改键=%s",
		pathOf(tool), (tool.Parent == LP.Character and "手上" or "非手上"), tostring(controller.Name),
		#order, total, tostring(linked), tostring(isSwitch), wroteKeys and "是" or "否"))
	for _, a in ipairs(order) do
		local list = groups[a]
		local first = list and list[1]
		local an = first and first:FindFirstChild("ActionName")
		logv(string.format("  · %s ×%d · 样例 %s · ActionName=%s", a, (list and #list or 0),
			(first and first.Name or "nil"), (an and an.Value or "-")))
	end

	-- 键位不生效的真因（v1.12 探针实证）：服务端只在「新建绑定」时把 DefaultInputKeyCode 写进 Bind 节点。
	-- 已经绑好的块再提交，它复用旧节点，键位一动不动（节点里还是 102=F），我们发的 113=Q 根本没落地。
	-- 所以带键位的提交改成：先把这批块逐方向 Unbind 掉 → 等线真断了 → 再全新 Bind，逼它建新节点、写新键。
	-- v1.52：只解「控制器 → 被控端」这一方向，保留反向；不能用 UnbindRF 整块清。
	local reverseTarget = nil
	local changed = {}

	local function hasBindAtt(block)
		local pp = block and block:FindFirstChild("PPart")
		local att = pp and pp:FindFirstChild("Att")
		return att ~= nil
	end

	State.keyVerifyToken = (State.keyVerifyToken or 0) + 1
	local keyVerifyToken = State.keyVerifyToken
	local keyRev = State.keysRev or 0

	local function forwardAlive(block)
		if not (block and block.Parent) then return false end
		for _, c in ipairs(controller:GetChildren()) do
			if c:IsA("Beam") and c.Attachment1 and c.Attachment1.Parent
				and ownerModel(c.Attachment1.Parent) == block then
				return true
			end
		end
		return false
	end

	-- 解绑成功但后续提交失败时，把已经拆掉的正向连接逐根挂回去。
	-- v1.54：只有真正经过“断 → 重挂 → 复查”的块才算“已恢复”；
	-- 一开始就 forwardAlive=true 的块说明服务端根本没断，单独记“未断开”，不能拿来充数。
	local function rollbackChanged()
		local already = 0
		local attempted = {}
		local failed = {}
		for _, blk in ipairs(changed) do
			if not (blk and blk.Parent) then
				table.insert(failed, tostring(blk and blk.Name or "?") .. "（方块不在了）")
			elseif forwardAlive(blk) then
				already = already + 1
			else
				local okR, why = false, "回滚函数不可用"
				if State.rebindLink then
					okR, why = State.rebindLink(tool, controller, blk)
				end
				if okR then
					table.insert(attempted, blk)
				else
					table.insert(failed, blk.Name .. "（" .. tostring(why) .. "）")
				end
			end
		end
		if #attempted > 0 then task.wait(0.6) end
		local recovered = 0
		for _, blk in ipairs(attempted) do
			if blk.Parent and forwardAlive(blk) then
				recovered = recovered + 1
			else
				table.insert(failed, blk.Name .. "（回滚后仍断开）")
			end
		end
		return recovered, already, failed
	end

	local function rollbackNote()
		if #changed == 0 then return "" end
		local recovered, already, failed = rollbackChanged()
		local parts = {}
		if recovered > 0 then table.insert(parts, "已恢复 " .. tostring(recovered) .. " 根") end
		if already > 0 then table.insert(parts, "原本就未断开 " .. tostring(already) .. " 根") end
		if #failed > 0 then table.insert(parts, "回滚失败 " .. tostring(#failed) .. " 根") end
		if #parts == 0 then parts[1] = "没有可恢复的线" end
		local note = "；" .. table.concat(parts, "，")
		if recovered + already < #changed then
			note = note .. "（需要重新框选连接）"
		end
		return note
	end

	if wroteKeys then
		-- v1.64：整块清的范围扩到驾驶座下所有可改键目标：轮子 / 伺服 / 活塞 / 门 / 灯。
		-- 原版 UnbindRF({目标块}) 会把 Beam 和 ControllerRef 一起清掉；只有两边都
		-- 不存在，服务端才会把下一发当成「新建绑定」，才会读第三参的键位表。
		-- v1.62 只清了 Beam，ControllerRef 还在，服务端仍按已绑定复用旧节点。
		local targets, list = {}, {}
		for _, a in ipairs(keyActions) do
			for _, node in ipairs(groups[a] or {}) do
				local blk = blockOfBind(node)
				if blk and not targets[blk] then
					targets[blk] = true
					table.insert(list, blk)
				end
			end
		end

		-- P0：解绑前先检查服务端要用的 PPart.Att；缺了就不动任何一根线。
		local bad = {}
		if #list == 0 then
			toast("驾驶座没有可改键的目标方块", 4, "warn")
			return
		end
		for _, blk in ipairs(list) do
			if not hasBindAtt(blk) then table.insert(bad, blk.Name) end
		end
		if #bad > 0 then
			warn("[WrenchPro] 改键前检查失败，缺 PPart.Att：" .. table.concat(bad, "、"))
			toast("改键前检查失败：" .. table.concat(bad, "、") .. " 缺少 PPart.Att；本次没有解绑，绑定保持原样", 4.5, "danger")
			return
		end

		-- 记录修改前「控制器被谁反向控制」：A 的 ControllerRef 指向 B，
		-- 代表 B → A 这条反向绑定。UnbindRF 会连反向一起清，这种块先跳过。
		local cref = controller:FindFirstChild("ControllerRef")
		if cref and cref:IsA("ObjectValue") and cref.Value and targets[cref.Value] then
			reverseTarget = cref.Value
		end
		if reverseTarget then
			for i, blk in ipairs(list) do
				if blk == reverseTarget then
					table.remove(list, i)
					targets[blk] = nil
					break
				end
			end
			toast("「" .. reverseTarget.Name .. "」是反向控制控制器的块，先跳过它的改键，避免把反线清掉", 3.2, "warn")
		end

		local ub = tool:FindFirstChild("UnbindRF", true)
		local okUb, ubErr = false, "扳手里没有 UnbindRF"
		if ub and #list > 0 then
			okUb, ubErr = pcall(function() ub:InvokeServer(list) end)
		end
		if okUb then
			for _, blk in ipairs(list) do
				if blk ~= reverseTarget then table.insert(changed, blk) end
			end
			logv("[WrenchPro] 带键位：UnbindRF 解绑 " .. tostring(#changed) .. " 块座位目标，再全新绑定")
			local waited, left = 0, #list
			repeat
				left = stillBound(controller, targets)
				if left == 0 then break end
				task.wait(0.15)
				waited = waited + 0.15
			until waited >= 4
			logv(string.format("[WrenchPro] 解绑核对：目标 %d 块 · 仍连着 %d 块（等了 %.2f 秒）",
				#list, left, waited))
			if left > 0 then
				warn("[WrenchPro] UnbindRF 后仍有 " .. tostring(left) .. " 块连着（Beam 或 ControllerRef 未清），停止提交")
				toast("改键前解绑没完成：还有 " .. tostring(left) .. " 块留着 ControllerRef / Beam" .. rollbackNote() .. "；这次没有继续提交", 4.5, "danger")
				return
			end
		else
			warn("[WrenchPro] UnbindRF 调用失败：" .. tostring(ubErr))
			toast("改键前解绑失败：" .. tostring(ubErr) .. "；这次没有继续提交", 4.5, "danger")
			return
		end
		-- 解绑完必须让服务端按「未全连」处理；否则第三参键位表会被当成已连好的空表。
		linked = false
	end

	-- v1.63：UnbindRF 之后重新扫一遍目标块。服务端可能把旧 Bind 节点换掉，
	-- 继续拿解绑前的 groups 发过去，轻则键位表对不上，重则把已销毁的实例发给 RF。
	local sendGroups, sendOrder = groups, order
	if wroteKeys then
		sendGroups, sendOrder = {}, {}
		local blocks, seenBlock = {}, {}
		for _, rows in pairs(groups) do
			for _, node in ipairs(rows) do
				local blk = blockOfBind(node)
				if blk and not seenBlock[blk] then
					seenBlock[blk] = true
					table.insert(blocks, blk)
				end
			end
		end
		for _, blk in ipairs(blocks) do
			for _, item in ipairs(bindNodesOf(blk)) do
				local a = State.bindActionFor(blk, item.node.Name, item.action)
				if not sendGroups[a] then
					sendGroups[a] = {}
					table.insert(sendOrder, a)
				end
				table.insert(sendGroups[a], item.node)
			end
		end
	end

	local sendTotal = 0
	for _, rows in pairs(sendGroups) do sendTotal = sendTotal + #rows end
	if #sendOrder == 0 then
		toast("解绑后目标块没有 Bind 节点了，这次没有提交；重新连接一次试试", 4, "danger")
		return
	end

	-- 参数协议已确认（对照你自己那份 builder_ui.v38 的 Adapter.bind）：
	--   rf:InvokeServer(动作组, { 控制器 }, 键位表, 已全连, 是否开关)
	-- 第 2 个参数必须是「控制器数组」，传单个实例服务端口会 # 一个 Instance 直接报错。
	local ok, err = pcall(function()
		return rf:InvokeServer(sendGroups, { controller }, keymap, linked, isSwitch)
	end)
	if not ok then
		local msg = tostring(err)
		local note = rollbackNote()
		warn("[WrenchPro] RF 报错：" .. msg .. note)
		-- 服务端挂线时会拿「方块.PPart.Att」当连接点；缺这个点的方块会让它抛这条。
		-- 直接把是哪个方块点出来，别再笼统地说“提交失败”。
		local badPath = string.match(msg, 'not a valid member of MeshPart "([^"]+)"')
		if badPath then
			local leaf = string.match(badPath, "%.([^%.]+)%.PPart$") or badPath
			logv("[WrenchPro] 定位：缺 Att 连接点的方块是「" .. badPath .. "」")
			toast("服务端在找「" .. leaf .. "」的 Att 连接点，但这块没有——它多半是放置时没开 MakeBinds：拆掉重放一次（放的时候把 MakeBinds 打开）" .. note, 4.5, "danger")
		else
			toast("提交失败：" .. msg .. note, 4, "danger")
		end
		return
	end
	logv("[WrenchPro] 提交通过：控制器数组 ×1（动作 " .. tostring(#sendOrder) .. "，Bind " .. tostring(sendTotal) .. "）")
	if wroteKeys then
		-- 先别清 dirty：服务端可能回包成功但没写 DefaultInputKeyCode。
		-- 2 秒后按节点实际值核对，确认落地才清；不落地就保持 dirty 并明确报错。
		logv("[WrenchPro] 本次带键位重写，等待 2 秒核对节点值")
	end

	-- 键位到底写没写进去：先看自己发的是什么，再看服务端把它存到哪
	pcall(function() probeKeys(controller, sendGroups, sendOrder, keymap) end)

	-- 服务端写 DefaultInputKeyCode 有延迟；统一等 2 秒再回读。
	-- v1.62：这里只做诊断，不再决定“成功/失败”。
	-- 你早前实测过：游戏里按键已经按新键响应，但本地 Bind 节点仍保留默认值；
	-- 服务端的键位不一定回写客户端 IntValue，再拿它对比只会稳定误报。
	if wroteKeys then
		task.spawn(function()
			task.wait(2)
			if keyVerifyToken ~= State.keyVerifyToken then return end
			local rows = {}
			for _, a in ipairs(sendOrder) do
				-- 按动作重新扫目标块当前的 Bind 节点；旧节点仅兜底。
				local sourceNodes, seen = {}, {}
				for _, node in ipairs(sendGroups[a] or {}) do
					local block = blockOfBind(node)
					if block then
						for _, item in ipairs(bindNodesOf(block)) do
							if item.action == a and not seen[item.node] then
								seen[item.node] = true
								table.insert(sourceNodes, item.node)
							end
						end
					end
				end
				if #sourceNodes == 0 then
					for _, node in ipairs(sendGroups[a] or {}) do
						if not seen[node] then
							seen[node] = true
							table.insert(sourceNodes, node)
						end
					end
				end

				local actuals = {}
				for _, node in ipairs(sourceNodes) do
					for _, code in ipairs(State.nodeKeyCodes(node)) do
						table.insert(actuals, code)
					end
				end
				local sent = keymap[a]
				rows[#rows + 1] = string.format("%s 节点=%s 本地实际=%s 本次发=%s",
					a, sourceNodes[1] and sourceNodes[1].Name or "nil",
					#actuals > 0 and table.concat(actuals, "/") or "nil", tostring(sent))
			end
			logv("[WrenchPro] 本地节点回读（仅诊断，不代表服务端没生效）：" .. table.concat(rows, " | "))

			-- 异步回读期间如果用户又手动改了键，keysRev 会变，不能再把新改动清掉。
			if keyRev == (State.keysRev or 0) then
				State.keysDirty = false
				logv("[WrenchPro] RF 已成功，键位 dirty 已清；以游戏内实际按键为准")
			else
				logv("[WrenchPro] 回读期间又有新改动，dirty 保持")
			end
		end)
	end

	-- 改键只动正向，反向 ControllerRef 和反向 Beam 必须还在；丢了就明确报出来，不再静默。
	if wroteKeys and reverseTarget then
		task.spawn(function()
			local function reverseAlive()
				if not reverseTarget.Parent then return false end
				local cref = controller:FindFirstChild("ControllerRef")
				if not (cref and cref:IsA("ObjectValue") and cref.Value == reverseTarget) then
					return false
				end
				for _, d in ipairs(reverseTarget:GetDescendants()) do
					if d:IsA("Beam") and d.Attachment1 and d.Attachment1.Parent
						and ownerModel(d.Attachment1.Parent) == controller then
						return true
					end
				end
				return false
			end
			local waited = 0
			while waited < 3 do
				task.wait(0.6)
				waited = waited + 0.6
				if reverseAlive() then return end
			end
			warn("[WrenchPro] 改键后反向绑定丢了：ControllerRef 或反向 Beam 不在 " .. tostring(reverseTarget and reverseTarget.Name))
			toast("改键后反向绑定丢了：原 " .. tostring(reverseTarget and reverseTarget.Name) .. " → 控制器 的方向没保住", 4.5, "danger")
		end)
	end

	local blockSet = {}
	for _, list in pairs(groups) do
		for _, node in ipairs(list) do
			if node.Parent then blockSet[node.Parent] = true end
		end
	end
	local blockCount = 0
	for _ in pairs(blockSet) do blockCount = blockCount + 1 end

	-- 原版 active() 最后一句就是 clearSelected()：提交完立刻清空选择。
	-- 这里对齐原版手感；要改键重提就重新框一次。
	clearSelection()
	refreshUi()

	toast(string.format("已提交 %d 块 · %d 个动作（%d 处 Bind）", blockCount, #sendOrder, sendTotal), 2.6, "ok")
	logv("[WrenchPro] RF ← 块=" .. tostring(blockCount) .. " 动作=" .. tostring(#sendOrder)
		.. " Bind=" .. tostring(sendTotal) .. " 已全连=" .. tostring(linked) .. " 开关=" .. tostring(isSwitch))
	for _, a in ipairs(order) do
		logv("  · " .. actionLabelFull(a) .. " → " .. keyLabel(KeyMap[a]))
	end

	-- 连线核对：按「每一块」查控制器上是否长出了指向它的 Beam。
	-- Beam 从服务端生成到客户端可见有延迟，所以轮询，不要定死某一刻去数。
	task.spawn(function()
		local list = {}
		for m in pairs(blockSet) do table.insert(list, m) end
		local waited = 0
		local matched = 0
		repeat
			matched = 0
			for _, m in ipairs(list) do
				if m.Parent and beamTo(controller, m) then matched = matched + 1 end
			end
			if matched >= #list then break end
			task.wait(0.3)
			waited = waited + 0.3
		until waited >= 9
		logv(string.format("[WrenchPro] 连线核对：%d/%d 块已长出 Beam（等了 %.1f 秒）", matched, #list, waited))
		if matched < #list then
			warn("[WrenchPro] 有块没长出 Beam：要么这次没真连上，要么 Beam 复制太慢（可稍后自己看一眼）。")
		end
		if State.equipped then scheduleBeams() end
	end)
end

local function runManualKeys(order, groups, controller)
	local i = 1
	local function step()
		if i > #order then
			local okBusy = withBusy("connect", function()
				commitBind(controller, groups, order)
			end)
			if not okBusy then
				toast("这次没有提交：界面还在忙，稍后再点一次", 3, "warn")
			end
			State.manualLock = nil
			refreshUi()
			return
		end
		local a = order[i]
		i = i + 1
		local function applyKey(name)
			if name == nil then
				State.manualLock = nil
				toast("已取消按键分配", 2, "warn")
				refreshUi()
				return
			end
			KeyMap[a] = name
			saveKey(a, name, true)
			refreshUi()
			step()
		end
		-- 触摸端没有键盘，改成点选面板
		if mobile() then
			openKeyInput(a, applyKey)
			return
		end
		promptKey(a, applyKey)
	end
	step()
end

local function doBind()
	local controller = pickController()
	if not controller then
		toast("先框选一个驾驶座（SeatInput）当控制器", 3, "warn")
		return
	end
	if selectedCount() <= 1 then
		toast("除了控制器，再框选要连的方块", 3, "warn")
		return
	end

	-- 方向看这行：起点（= 谁先点 / 座位）→ 其余方块
	do
		local names = {}
		for _, m in ipairs(State.order) do
			names[#names + 1] = (m == controller and "★" or "") .. m.Name
		end
		logv("[WrenchPro] 选区顺序：" .. table.concat(names, " → ") .. "（★=起点）")
	end

	-- v1.58：驾驶座收集可改键动作组；非驾驶座只收集原始 Bind，用来连接，不带键位。
	local keyOnly = isSeatTagged(controller)
	local groups, order, count, emptyBlocks, skipped = collectGroups(controller, keyOnly)
	if count == 0 then
		if skipped > 0 then
			toast("选中的都是逻辑门 / 延迟类互联，不能改键；只有驾驶座 → 方块的连接才能改键", 4, "warn")
			return
		end
		toast("选中的方块没有 Bind 节点（放置时要开 MakeBinds）", 3.4, "warn")
		return
	end
	if not order or #order == 0 then
		toast("没有可提交的动作组", 3, "warn")
		return
	end
	if emptyBlocks > 0 then
		logv("[WrenchPro] 有 " .. tostring(emptyBlocks) .. " 块没有 Bind 节点，已跳过")
	end
	if skipped > 0 then
		logv("[WrenchPro] 跳过 " .. tostring(skipped) .. " 处非驾驶座互联 Bind（逻辑门 / 延迟不能改键）")
	end

	if not keyOnly then
		logv("[WrenchPro] 控制器不是驾驶座：只连接，不写键位")
		commitBind(controller, groups, order, true)
		return
	end

	if State.autoKey then
		local changed = assignAutoKeys(order, groups)
		if changed then State.keysDirty = true end
		refreshUi()
		commitBind(controller, groups, order)
	else
		-- 手动逐键会跨很多帧，runBusy 在这里已经返回；用 manualLock 把整段锁住。
		State.manualLock = true
		local ok, err = pcall(runManualKeys, order, groups, controller)
		if not ok then
			State.manualLock = nil
			warn("[WrenchPro] 手动键位启动失败：" .. tostring(err))
			toast("手动键位启动失败：" .. tostring(err), 3.5, "danger")
			refreshUi()
		end
	end
end

-- ------------------------- 解除 -------------------------

-- 把当前场上每根线读成「Att0 那端 → Att1 那端」+ 两端方块引用。
-- 解除前存一份、解除后对比：掉了哪几根、留下哪几根，一目了然。
local function beamLinks()
	local out = {}
	pcall(function()
		for _, b in ipairs(CollectionService:GetTagged("Beam")) do
			if b:IsA("Beam") then
				local from = ownerModel(b.Attachment0 and b.Attachment0.Parent)
				local to = ownerModel(b.Attachment1 and b.Attachment1.Parent)
				if from and to then
					table.insert(out, { from = from, to = to, key = from.Name .. " → " .. to.Name })
				end
			end
		end
	end)
	return out
end


-- Bind 节点的键位：IntValue 直接拿数值；其它类名走面板 / 存档键位
local function nodeKeyValue(node, action)
	if node:IsA("IntValue") then
		local ok, v = pcall(function() return node.Value end)
		if ok and v ~= nil then return v end
	end
	local k = KeyMap[action]
	if not (k and validKey(k)) then k = loadKey(action) end
	if k and validKey(k) then return keyValue(k) end
	return -1
end

-- 按「控制器 from → 被控 to」把一根线重建回来。
-- 探针 v1.2 实证：RF 会重新长出 Beam，并把 ControllerRef 写回被控端，
-- 所以「先整对解掉、再把要保留的方向重连」是可行的，不需要在 Beam 层补。
local function rebindLink(tool, from, to)
	if not (from and to and from.Parent and to.Parent) then return false, "方块不在了" end
	if not tool then return false, "扳手不在了" end
	local rf = tool:FindFirstChild("RF")
	if not rf then return false, "扳手里没有 RF" end
	local list = bindNodesOf(to)
	if #list == 0 then return false, "被控端没有 Bind 记录" end
	local groups, order = {}, {}
	for _, item in ipairs(list) do
		local a = item.action
		if not groups[a] then
			groups[a] = {}
			table.insert(order, a)
		end
		table.insert(groups[a], item.node)
	end
	local keymap = {}
	for _, a in ipairs(order) do keymap[a] = nodeKeyValue(groups[a][1], a) end
	local ok, err = pcall(function() rf:InvokeServer(groups, { from }, keymap, false, true) end)
	if not ok then return false, tostring(err) end
	return true
end

State.rebindLink = rebindLink

local function doUnbind()
	local tool = ensureToolInHand()
	if not tool then return end
	local rf = tool:FindFirstChild("RF")
	if not rf then
		toast("扳手里没有 RF", 3, "danger")
		return
	end
	if selectedCount() == 0 then
		toast("先选中要解除的方块", 3, "warn")
		return
	end

	-- 起点必须是控制器，不能按框选顺序取第一块：sweep 的扫描顺序不保证座位在首位。
	local sender = State.controller
	if not (sender and sender.Parent) then sender = pickController() end
	if not (sender and sender.Parent) then sender = State.order[1] end
	if not (sender and sender.Parent) then
		toast("起点方块不在了，重新选一次", 3, "warn")
		return
	end

	-- 目标 = 除控制器之外的所有选中块；只选控制器时按「这块相关的线全解」处理
	local targets, targetNames, tcount = {}, {}, 0
	for _, m in ipairs(State.order) do
		if m and m.Parent and m ~= sender then
			targets[m] = true
			table.insert(targetNames, m.Name)
			tcount = tcount + 1
		end
	end

	-- v1.50：整场只读一次 Beam 列表。v1.49 是每根线都 GetTagged 全扫一遍，
	-- 线多的时候光扫表就能把帧拖住，看起来就是「点解除卡一会」。
	local allLinks = beamLinks()
	local links = {}
	for _, l in ipairs(allLinks) do
		if l.from == sender or l.to == sender then
			table.insert(links, l)
		end
	end
	if #links == 0 then
		toast(sender.Name .. " 身上没有线", 2.8, "warn")
		return
	end

	local del, keep = {}, {}
	for _, l in ipairs(links) do
		local cut = (l.from == sender and targets[l.to] == true)
		if tcount == 0 then cut = true end
		if cut then
			table.insert(del, l)
		else
			table.insert(keep, l)
		end
	end

	if tcount > 0 and #del == 0 then
		toast("这两块之间没有 " .. sender.Name .. " 发出的线", 3, "warn")
		return
	end

	local delNames = {}
	for _, l in ipairs(del) do
		table.insert(delNames, l.from.Name .. " → " .. l.to.Name)
	end

	logv(string.format("[WrenchPro] 解除 v1.54：控制器=%s · 目标 %d 块 · 逐方向删 %d 根（%s）· 保留 %d 根",
		sender.Name, tcount, #del, table.concat(delNames, " | "), #keep))

	-- 2026-11-30 抓包实证：原版「解除绑定块」= RF(被控端的 Bind 组表, {控制器}, {}, true, false)
	-- 服务端只删 controller → controlled 这一根，反向线不动。
	local function unbindOne(from, to)
		if not (from and to and from.Parent and to.Parent) then
			return false, "方块不在了"
		end
		local list = bindNodesOf(to)
		if #list == 0 then
			return false, "被控端没有 Bind 记录"
		end
		local groups, order = {}, {}
		for _, item in ipairs(list) do
			local a = item.action
			if not groups[a] then
				groups[a] = {}
				table.insert(order, a)
			end
			table.insert(groups[a], item.node)
		end
		local ok, err = pcall(function()
			rf:InvokeServer(groups, { from }, {}, true, false)
		end)
		if not ok then
			return false, tostring(err)
		end
		return true
	end

	local failed = {}
	for _, l in ipairs(del) do
		local ok2, why = unbindOne(l.from, l.to)
		if not ok2 then
			table.insert(failed, l.from.Name .. " → " .. l.to.Name .. "（" .. tostring(why) .. "）")
		end
	end

	-- 等一轮复制，再只扫一次
	task.wait(0.7)
	local counts = beamLinks()
	local countMap = {}
	for _, l in ipairs(counts) do
		local row = countMap[l.from]
		if not row then
			row = {}
			countMap[l.from] = row
		end
		row[l.to] = (row[l.to] or 0) + 1
	end
	local function countOf(from, to)
		local row = countMap[from]
		return row and row[to] or 0
	end
	local function anyDelLeft()
		for _, l in ipairs(del) do
			if countOf(l.from, l.to) > 0 then
				return true
			end
		end
		return false
	end
	if anyDelLeft() then
		task.wait(0.6)
		countMap = {}
		for _, l in ipairs(beamLinks()) do
			local row = countMap[l.from]
			if not row then
				row = {}
				countMap[l.from] = row
			end
			row[l.to] = (row[l.to] or 0) + 1
		end
	end

	local wrongDel, wrongKeep = {}, {}
	for _, l in ipairs(del) do
		if countOf(l.from, l.to) > 0 then
			table.insert(wrongDel, l.from.Name .. " → " .. l.to.Name)
		end
	end
	for _, l in ipairs(keep) do
		if countOf(l.from, l.to) == 0 then
			table.insert(wrongKeep, l.from.Name .. " → " .. l.to.Name)
		end
	end

	if #failed > 0 then
		warn("[WrenchPro] 解除失败 " .. tostring(#failed) .. " 根：" .. table.concat(failed, " | "))
	end
	if #wrongDel > 0 then
		warn("[WrenchPro] 应该断掉却还在的线：" .. table.concat(wrongDel, " | "))
	end
	if #wrongKeep > 0 then
		warn("[WrenchPro] 应该保留却没了的线：" .. table.concat(wrongKeep, " | "))
	end

	local okAll = (#failed == 0 and #wrongDel == 0 and #wrongKeep == 0)
	if okAll then
		if tcount > 0 then
			toast(string.format("已断开 %s → %s%s", sender.Name, table.concat(targetNames, "/"),
				#keep > 0 and ("，其余 " .. tostring(#keep) .. " 根保持不动") or ""), 3, "ok")
		else
			toast("已解除 " .. sender.Name .. " 的 " .. tostring(#delNames) .. " 根线", 2.6, "ok")
		end
		-- 只有真正确认成功才清空选区；失败时保留框选，用户可以直接重试
		clearSelection()
	else
		toast("解绑结果和预期不一致，已保留当前选择，可以直接再点一次；详情看日志", 4, "warn")
	end

	refreshUi()
end

-- ------------------------- 框选 -------------------------
-- 视觉：极细冷青边框 + 8% 填充 + 四角括号 + 左上块数胶囊 + 右下尺寸读数。
-- 逻辑（inRect / sweep / startDrag / finishDrag）与原版完全一致，只换表现。

local function showBox(on)
	local f = State.boxFrame
	if not f then return end
	f.Visible = on
	if on then
		f.BackgroundTransparency = 0.93
		if State.boxStroke then State.boxStroke.Transparency = 0.55 end
		for _, b in ipairs(State.boxBrackets or {}) do
			b.BackgroundTransparency = 0.5
			tw(b, { BackgroundTransparency = 0.12 }, EASE_SOFT)
		end
	else
		for _, b in ipairs(State.boxBrackets or {}) do
			b.BackgroundTransparency = 0.12
		end
	end
end

local function updateBox(a, b, count)
	local f = State.boxFrame
	if not f then return end
	local x1 = math.min(a.X, b.X)
	local y1 = math.min(a.Y, b.Y)
	local x2 = math.max(a.X, b.X)
	local y2 = math.max(a.Y, b.Y)
	local w = math.max(x2 - x1, 1)
	local h = math.max(y2 - y1, 1)

	f.Position = UDim2.new(0, x1, 0, y1)
	f.Size = UDim2.new(0, w, 0, h)

	if State.boxCountText then
		State.boxCountText.Text = tostring(count) .. " 块"
	end
	if State.boxDimsText then
		State.boxDimsText.Text = tostring(math.floor(w)) .. " × " .. tostring(math.floor(h))
	end

	-- 框太小的时候胶囊会盖住画面，直接收起来
	if State.boxCount then
		State.boxCount.Visible = w >= 96 and h >= 34
	end
	if State.boxDims then
		State.boxDims.Visible = w >= 168 and h >= 62
	end
end

local function inRect(p, a, b)
	local x1 = math.min(a.X, b.X)
	local y1 = math.min(a.Y, b.Y)
	local x2 = math.max(a.X, b.X)
	local y2 = math.max(a.Y, b.Y)
	return p.X >= x1 and p.X <= x2 and p.Y >= y1 and p.Y <= y2
end

local function sweep(a, b)
	local blocks = collectBlocks()
	for _, model in ipairs(blocks) do
		if model.Parent and not State.sel[model] then
			local pp = model.PrimaryPart
			if pp then
				local sp = project(pp.Position)
				if sp and inRect(sp, a, b) then
					addSelection(model)
				end
			end
		end
	end
end

local function startDrag(pos, additive)
	State.press.dragging = true
	State.press.additive = additive
	if not additive then clearSelection() end
	showBox(true)
	updateBox(pos, pos, selectedCount())
	-- 手机上框选期间必须锁相机，否则拖动就是在转视角
	if mobile() then lockCamera() end
end

local function finishDrag()
	State.press.dragging = false
	showBox(false)
	if mobile() then unlockCamera() end
	refreshUi()
end
-- ------------------------- 相机锁 -------------------------

function lockCamera()
	if State.camLocked then return end
	local cam = curCam()
	if not cam then return end
	local subject = cam.CameraSubject
	local root = subject
	if subject and subject:IsA("Humanoid") then root = subject.RootPart end
	if not root or not root.Parent then return end

	State.camLocked = true
	cam.CameraType = Enum.CameraType.Scriptable
	local offsetPos = root.CFrame.Position - cam.CFrame.Position
	local offsetRot = cam.CFrame - cam.CFrame.Position
	pcall(function()
		RunService:BindToRenderStep(CAM_BIND, Enum.RenderPriority.Camera.Value, function()
			local c = curCam()
			if not c or not root or not root.Parent then return end
			c.CFrame = offsetRot + root.CFrame.Position - offsetPos
		end)
	end)
end

function unlockCamera()
	if not State.camLocked then return end
	State.camLocked = false
	pcall(function()
		RunService:UnbindFromRenderStep(CAM_BIND)
	end)
	local cam = curCam()
	if cam then cam.CameraType = Enum.CameraType.Custom end
end

-- ------------------------- 输入 -------------------------

local function hoverAt(pos)
	if not State.hoverSB then return end
	if overUI(pos) then
		State.hoverSB.Adornee = nil
		return
	end
	local part = rayAt(pos)
	local m = nil
	if part then
		local a = blockInfo(part)
		m = a
	end
	if m and hasMark(m) then
		State.hoverSB.Adornee = m
	else
		State.hoverSB.Adornee = nil
	end
end

local function clickAt(pos, additive)
	local part = rayAt(pos)
	local model, _, owned = nil, nil, false
	if part then
		model, _, owned = blockInfo(part)
	end

	if model and owned and hasMark(model) then
		if State.sel[model] then
			-- 原版 toggleSelected：点已选中的块 = 把它移出选集，不会顺手动别的块
			deselect(model)
		else
			-- 原版口径：点未选中的块 = 加进选集，绝不顶掉已有选择。
			-- 想重新选一批就先点空地（或 Shift 点空的叠加规则）清空。
			addSelection(model)
		end
		refreshUi()
		return
	end
	-- 原版口径：点空地什么都不做，选中集合原样保留（不会自动清空）。
	-- 想立刻清空：按住 Shift 点空地，或者点面板上的「清空」。
	if additive then
		clearSelection()
		refreshUi()
	end
end

-- 双指框选用到的几个函数：先声明成局部，实体定义在输入回调后面（运行时才会调用，顺序无所谓）
local touchCount, touchBounds, beginPinchBox, endPinchBox

local function onInputBegan(input, gp)
	if gp then return end
	if State.prompting then return end
	if State.busy or State.manualLock then return end
	if State.pinching then return end
	if not State.equipped then return end
	local isMouse = input.UserInputType == Enum.UserInputType.MouseButton1
	local isTouch = input.UserInputType == Enum.UserInputType.Touch
	if not (isMouse or isTouch) then return end

	local pos = pointerPos(input)
	if overUI(pos) then return end

	if isTouch then
		State.touches = State.touches or {}
		State.touchOrder = State.touchOrder or {}
		State.touches[input] = pos
		table.insert(State.touchOrder, input)
		-- 第二根手指落下 = 双指框选开始；这一下不算点击
		if touchCount() >= 2 and not State.pinching then
			State.press = nil
			beginPinchBox()
			return
		end
		if State.pinching then return end
	end

	State.press = {
		down = true,
		start = pos,
		last = pos,
		touch = isTouch,
		input = input,
		dragging = false,
		additive = shiftDown(),
	}
end

local function onInputChanged(input, gp)
	local p = State.press
	local isMouseMove = input.UserInputType == Enum.UserInputType.MouseMovement
	local isTouchMove = input.UserInputType == Enum.UserInputType.Touch

	if isMouseMove and not (p and p.down) then
		-- 没按下时只做悬停描边
		if State.equipped then
			local now = os.clock()
			if now - State.hoverAt > 0.06 then
				State.hoverAt = now
				hoverAt(pointerPos(input))
			end
		end
		return
	end

	if isTouchMove then
		if State.touches and State.touches[input] then State.touches[input] = pointerPos(input) end
		if State.pinching then
			local pp = State.press
			local a, b = State.pinchA, State.pinchB
			if pp and a and b then
				-- 一根手指管左下角、另一根管右上角：框就是这两指之间的矩形（两指交叉会自动翻角）
				local pa, pb = State.touches[a], State.touches[b]
				if pa and pb then
					pp.start = Vector2.new(math.min(pa.X, pb.X), math.min(pa.Y, pb.Y))
					pp.last = Vector2.new(math.max(pa.X, pb.X), math.max(pa.Y, pb.Y))
					-- 非叠加模式：每帧按当前矩形重算，缩回去也会跟着少选（和抹子一样）
					if not pp.additive then
						local now = os.clock()
						if now - (State.pinchSweepAt or 0) > 0.05 then
							State.pinchSweepAt = now
							clearSelection()
							sweep(pp.start, pp.last)
						end
					end
					updateBox(pp.start, pp.last, selectedCount())
				end
			end
			return
		end
	end

	if not (p and p.down) then return end
	if not (isMouseMove or isTouchMove) then return end
	-- v1.17：手机上单指滑动只用来转视角，不框选（框选走双指）
	if isTouchMove and mobile() then return end
	if isTouchMove and p.input ~= input then return end

	p.last = pointerPos(input)
	if not p.dragging then
		local dx = p.last.X - p.start.X
		local dy = p.last.Y - p.start.Y
		if (dx * dx + dy * dy) > 400 then
			if State.boxOn then
				startDrag(p.start, p.additive)
			else
				p.down = false
				return
			end
		end
		return
	end

	sweep(p.start, p.last)
	updateBox(p.start, p.last, selectedCount())
end

local function onInputEnded(input, gp)
	if input.UserInputType == Enum.UserInputType.Touch then
		local function forgetTouch(t)
			if State.touches then State.touches[t] = nil end
			if State.touchOrder then
				for i, v in ipairs(State.touchOrder) do
					if v == t then
						table.remove(State.touchOrder, i)
						break
					end
				end
			end
		end
		if State.pinching then
			if input == State.pinchA or input == State.pinchB then
				-- 先用手还按着时的坐标收尾，再忘了它
				endPinchBox()
				forgetTouch(input)
				return
			end
			forgetTouch(input)
			return
	end
		forgetTouch(input)
	end
	local p = State.press
	if not p or not p.down then return end
	if input.UserInputType ~= Enum.UserInputType.Touch and input.UserInputType ~= Enum.UserInputType.MouseButton1 then
		return
	end
	if p.touch and p.input ~= input then return end
	p.down = false

	if p.dragging then
		if p.last then
			sweep(p.start, p.last)
		end
		finishDrag()
	else
		if p.start then clickAt(p.start, shiftDown()) end
	end
	State.press = nil
end

-- v1.17：手机端双指框选——自己数手指，不依赖 TouchPinch
--   原因：UserInputService.TouchPinch 只在「两指捏合/旋转」手势里稳定触发，两指平行拖动经常一次都不来，
--        所以照搬抹子用 TouchPinch 在这台机器上等于没有框选。
--   做法：记下每根手指的位置，第二根手指落下就开框（两指中点当起点），两指怎么动框跟到哪，全部抬起收尾。
touchCount = function()
	local n = 0
	for _ in pairs(State.touches or {}) do n = n + 1 end
	return n
end

-- 当前所有手指的外接矩形：返回 (左上, 右下)
touchBounds = function()
	local minX, minY, maxX, maxY
	for _, tp in pairs(State.touches or {}) do
		if not minX or tp.X < minX then minX = tp.X end
		if not minY or tp.Y < minY then minY = tp.Y end
		if not maxX or tp.X > maxX then maxX = tp.X end
		if not maxY or tp.Y > maxY then maxY = tp.Y end
	end
	if not minX then return nil, nil end
	return Vector2.new(minX, minY), Vector2.new(maxX, maxY)
end

beginPinchBox = function()
	local order = State.touchOrder or {}
	local a, b = order[1], order[2]
	if not (a and b) then return end
	local pa, pb = State.touches[a], State.touches[b]
	if not (pa and pb) then return end
	if not State.boxOn then
		toast("框选是关着的：点一下面板上的「框选 开」再双指拖", 3, "warn")
		return
	end
	State.pinching = true
	State.pinchA, State.pinchB = a, b
	State.pinchSweepAt = 0
	State.press = {
		down = true,
		start = Vector2.new(math.min(pa.X, pb.X), math.min(pa.Y, pb.Y)),
		last = Vector2.new(math.max(pa.X, pb.X), math.max(pa.Y, pb.Y)),
		touch = true, dragging = false, additive = shiftDown(), pinch = true,
	}
	startDrag(State.press.start, shiftDown())
	if not State.press.additive then
		clearSelection()
		sweep(State.press.start, State.press.last)
	end
	updateBox(State.press.start, State.press.last, selectedCount())
end

endPinchBox = function()
	if not State.pinching then return end
	local p = State.press
	if p then
		local pa = State.touches[State.pinchA]
		local pb = State.touches[State.pinchB]
		if pa and pb then
			p.start = Vector2.new(math.min(pa.X, pb.X), math.min(pa.Y, pb.Y))
			p.last = Vector2.new(math.max(pa.X, pb.X), math.max(pa.Y, pb.Y))
		end
		sweep(p.start, p.last)
		finishDrag()
	end
	State.press = nil
	State.pinching = false
	State.pinchA, State.pinchB = nil, nil
end
-- ------------------------- 界面 -------------------------
-- 设计语言：精密仪器 / 制图板 HUD。
--   · 近黑石墨面板、单一冷青强调色、紫罗兰只留给控制器；
--   · 左侧 2px 渐变边缘轨 + 顶部一道 1px 环境光；
--   · 巨型 GothamBlack 读数 + 右侧 mono 小表 + 发丝分隔线；
--   · 桌面 348 × 434，触摸 330 × 384，两套坐标各自排好，不靠整体缩放硬凑。

local UI = (function()
	if mobile() then
		return {
			mobile = true,
			w = 330, h = 384, pad = 14,
			titleY = 4, titleSize = 17, microY = 26,
			verX = 242, verW = 46, verY = 10, colX = 294, colY = 6,
			hair1 = 42,
			heroY = 50, railH = 44, numX = 24, numY = 54, numH = 34, numSize = 28, unitY = nil,
			divX = 116, sideX = 128, sideY = 38, sideLabelY = 44, sideH = 22, sideSize = 17,
			side2Y = 72, side2LabelY = 78,
			ctrlY = 104, ctrlLabelY = 106,
			hair2 = 130,
			secY = 137,
			listY = 155, listH = 102, rowW = 302, rowH = 30, rowGap = 4,
			chipW = 58, chipH = 24, chipSize = 12, nameSize = 13,
			swY = 263, swRowH = 33, swW = 147, swGap = 8,
			btnY = 304, btnH = 42, primW = 154, secW = 66, secGap = 8,
			btnText = 13, smallText = 11,
			footY = 354, footSize = 10,
			deltaX = 62, deltaY = 58,
		}
	end
	return {
		mobile = false,
		w = 348, h = 434, pad = 18,
		titleY = 3, titleSize = 17, microY = 27,
		verX = 246, verW = 54, verY = 10, colX = 302, colY = 6,
		hair1 = 42,
		heroY = 52, railH = 52, numX = 28, numY = 52, numH = 46, numSize = 40, unitY = 103,
		divX = 152, sideX = 166, sideY = 38, sideLabelY = 44, sideH = 26, sideSize = 18,
		side2Y = 72, side2LabelY = 78,
		ctrlY = 132, ctrlLabelY = 130,
		hair2 = 172,
		secY = 177,
		listY = 199, listH = 94, rowW = 312, rowH = 28, rowGap = 4,
		chipW = 46, chipH = 20, chipSize = 10, nameSize = 12,
		swY = 302, swRowH = 28,
		btnY = 368, btnH = 34, primW = 164, secW = 66, secGap = 8,
		btnText = 13, smallText = 11,
		footY = 410, footSize = 10,
		deltaX = 80, deltaY = 58,
	}
end)()

local function fmt2(n)
	if n < 0 then return tostring(n) end
	if n < 100 then return string.format("%02d", n) end
	return tostring(n)
end

-- 把 "BATCH BIND" 拉成 "B A T C H  B I N D"，mono 小字立刻有仪表味
local function spread(s)
	local out = string.gsub(s, "%S", "%0 ")
	out = string.gsub(out, "^%s*(.-)%s*$", "%1")
	return out
end

-- 按字符（不是字节）截断：中文方块名不会切出半个字
local function clip(s, n)
	s = tostring(s or "")
	local len = utf8.len(s)
	if not len or len <= n then return s end
	local off = utf8.offset(s, n + 1)
	if not off then return s end
	return string.sub(s, 1, off - 1) .. "…"
end

local function hairline(parent, x, y, w, alpha)
	return mk("Frame", {
		BackgroundColor3 = PAL.text,
		BackgroundTransparency = alpha or 0.9,
		BorderSizePixel = 0,
		Position = UDim2.new(0, x, 0, y),
		Size = UDim2.new(0, w, 0, 1),
	}, parent)
end

-- ------------------------- 数字滚动 -------------------------
-- 读数不做生硬的 Text 替换：NumberValue 逐帧取整，配合 "+N" 增量小字。

local function setNumber(lbl, target, color)
	if not lbl then return end
	local rec = State.num[lbl]
	if not rec then
		rec = { cur = 0 }
		State.num[lbl] = rec
		lbl.Text = "00"
	end

	if rec.t then pcall(function() rec.t:Cancel() end); rec.t = nil end
	if rec.conn then pcall(function() rec.conn:Disconnect() end); rec.conn = nil end
	if rec.nv then pcall(function() rec.nv:Destroy() end); rec.nv = nil end

	local from = rec.cur or 0
	if from ~= target then
		local nv = Instance.new("NumberValue")
		nv.Value = from
		if State.root then nv.Parent = State.root end
		rec.nv = nv
		rec.conn = nv.Changed:Connect(function()
			local v = math.floor(nv.Value + 0.5)
			rec.cur = v
			if lbl.Parent then lbl.Text = fmt2(v) end
		end)
		rec.t = TweenService:Create(nv,
			TweenInfo.new(0.3, Enum.EasingStyle.Quart, Enum.EasingDirection.Out),
			{ Value = target })
		rec.t:Play()
		task.delay(0.42, function()
			if rec.nv == nv then
				if rec.conn then pcall(function() rec.conn:Disconnect() end); rec.conn = nil end
				if rec.nv then pcall(function() rec.nv:Destroy() end); rec.nv = nil end
				rec.cur = target
				if lbl.Parent then lbl.Text = fmt2(target) end
			end
		end)
	else
		lbl.Text = fmt2(target)
	end

	if color then
		local c = (target == 0) and PAL.faint or color
		if lbl.TextColor3 ~= c then
			-- 直接开 tween，不走 tw：intro 的透明度 tween 不能把颜色动画按一半掐掉
			TweenService:Create(lbl, EASE_SOFT, { TextColor3 = c }):Play()
		end
	end
end

local function popDelta(delta)
	if delta == 0 or not State.dock then return end
	local now = os.clock()
	if now - (State.deltaAt or 0) < 0.22 then return end
	State.deltaAt = now

	local lbl = mk("TextLabel", {
		Name = "Delta",
		BackgroundTransparency = 1,
		Position = UDim2.new(0, UI.deltaX, 0, UI.deltaY),
		Size = UDim2.new(0, 64, 0, 14),
		Font = Enum.Font.Code,
		TextSize = 10,
		TextColor3 = delta > 0 and PAL.accent2 or PAL.sub,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = (delta > 0 and "+" or "-") .. tostring(math.abs(delta)),
		ZIndex = 5,
	}, State.dock)

	tw(lbl, {
		Position = UDim2.new(0, UI.deltaX, 0, UI.deltaY - 14),
		TextTransparency = 1,
	}, TweenInfo.new(0.7, Enum.EasingStyle.Quart, Enum.EasingDirection.Out))
	task.delay(0.75, function()
		pcall(function() lbl:Destroy() end)
	end)
end

-- ------------------------- 开关 -------------------------

local function paintSwitch(sw, on)
	if not sw or sw.on == on then return end
	sw.on = on
	local x = on and (sw.trackW - sw.knobW - 2) or 2
	tw(sw.knob, { Position = UDim2.new(0, x, 0, 2) }, EASE_SNAP)
	tw(sw.track, { BackgroundColor3 = on and PAL.accent or Color3.fromRGB(52, 59, 72) }, EASE_SNAP)
	if sw.state then
		sw.state.Text = on and "开" or "关"
		tw(sw.state, { TextColor3 = on and PAL.accent or PAL.faint }, EASE_SOFT)
	end
end

local function buildToggle(parent, x, y, w, h, title, caption, getOn, onClick, card)
	local isOn = (getOn and getOn()) and true or false
	local btn = mk("TextButton", {
		Name = "Toggle_" .. title,
		Position = UDim2.new(0, x, 0, y),
		Size = UDim2.new(0, w, 0, h),
		BackgroundColor3 = PAL.text,
		BackgroundTransparency = card and 0.955 or 1,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Text = "",
	}, parent)
	if card then
		corner(btn, 9)
		stroke(btn, PAL.line, 0.94, 1)
	end

	mk("TextLabel", {
		BackgroundTransparency = 1,
		Position = UDim2.new(0, card and 10 or 0, 0, card and 0 or 1),
		Size = UDim2.new(0, w - 70, 0, card and h or 14),
		Font = Enum.Font.GothamBold,
		TextSize = 11,
		TextColor3 = PAL.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = title,
	}, btn)

	if caption and not card then
		mk("TextLabel", {
			BackgroundTransparency = 1,
			Position = UDim2.new(0, 0, 0, 15),
			Size = UDim2.new(0, 180, 0, 10),
			Font = Enum.Font.Code,
			TextSize = 7,
			TextColor3 = PAL.faint,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = spread(caption),
		}, btn)
	end

	local state = mk("TextLabel", {
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(0, w - 48, 0.5, 0),
		Size = UDim2.new(0, 26, 0, 12),
		Font = Enum.Font.Gotham,
		TextSize = 9,
		TextColor3 = isOn and PAL.accent or PAL.faint,
		TextXAlignment = Enum.TextXAlignment.Right,
		Text = isOn and "开" or "关",
	}, btn)

	local tw_, th_ = card and 36 or 40, card and 20 or 22
	local track = mk("Frame", {
		Name = "Track",
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, card and -8 or 0, 0.5, 0),
		Size = UDim2.new(0, tw_, 0, th_),
		BackgroundColor3 = isOn and PAL.accent or Color3.fromRGB(52, 59, 72),
		BorderSizePixel = 0,
	}, btn)
	corner(track, th_ / 2)
	stroke(track, PAL.line, 0.86, 1)

	local kw = card and 16 or 18
	local knob = mk("Frame", {
		Name = "Knob",
		Position = UDim2.new(0, 2, 0, 2),
		Size = UDim2.new(0, kw, 0, kw),
		BackgroundColor3 = Color3.fromRGB(238, 244, 251),
		BorderSizePixel = 0,
	}, track)
	corner(knob, kw / 2)

	local sw = { track = track, knob = knob, state = state, trackW = tw_, knobW = kw, on = isOn }
	if isOn then
		knob.Position = UDim2.new(0, tw_ - kw - 2, 0, 2)
	end

	btn.Activated:Connect(function()
		local cur = (getOn and getOn()) and true or false
		if onClick then onClick(not cur) end
	end)

	if card then
		btn.MouseEnter:Connect(function()
			tw(btn, { BackgroundTransparency = 0.93 }, EASE_SOFT)
		end)
		btn.MouseLeave:Connect(function()
			tw(btn, { BackgroundTransparency = 0.955 }, EASE_SOFT)
		end)
	end

	return sw
end

-- ------------------------- 列表重建 -------------------------

local function revealRow(row, baseY, i)
	local texts = {}
	for _, d in ipairs(row:GetDescendants()) do
		if d:IsA("TextLabel") or d:IsA("TextButton") then
			texts[#texts + 1] = d
			d.TextTransparency = 1
		end
	end
	row.Position = UDim2.new(0, 0, 0, baseY + 7)
	task.delay(i * 0.028, function()
		if not row.Parent then return end
		-- 位置用独立 tween：鼠标悬停的底色 tw 不能把 slide-in 取消在半路
		TweenService:Create(row, EASE_SNAP, { Position = UDim2.new(0, 0, 0, baseY) }):Play()
		for _, d in ipairs(texts) do
			if d.Parent then tw(d, { TextTransparency = 0 }, EASE_SNAP) end
		end
	end)
end

local function rebuildList(order, groups, emptyText)
	local list = State.list
	if not list then return end
	list:ClearAllChildren()
	State.rows = {}

	-- 空态：四个角括号 + 一句提示，比一行灰字更像“待命”
	if #order == 0 then
		local box = mk("Frame", {
			Name = "Empty",
			AnchorPoint = Vector2.new(0.5, 0),
			Position = UDim2.new(0.5, 0, 0, 18),
			Size = UDim2.new(0, 180, 0, 48),
			BackgroundTransparency = 1,
		}, list)
		local marks = {
			{ 0, 0, 0, 0 }, { 1, 0, 1, 0 }, { 0, 1, 0, 1 }, { 1, 1, 1, 1 },
		}
		for _, m in ipairs(marks) do
			local ax, ay, px, py = m[1], m[2], m[3], m[4]
			local hbar = mk("Frame", {
				AnchorPoint = Vector2.new(ax, ay),
				Position = UDim2.new(ax, 0, py == 1 and 1 or 0, py == 1 and -1 or 0),
				Size = UDim2.new(0, 10, 0, 1),
				BackgroundColor3 = PAL.accent,
				BackgroundTransparency = 0.55,
				BorderSizePixel = 0,
			}, box)
			local vbar = mk("Frame", {
				AnchorPoint = Vector2.new(ax, ay),
				Position = UDim2.new(px == 1 and 1 or 0, px == 1 and -1 or 0, ay, 0),
				Size = UDim2.new(0, 1, 0, 10),
				BackgroundColor3 = PAL.accent,
				BackgroundTransparency = 0.55,
				BorderSizePixel = 0,
			}, box)
			hbar.Name = "Mark"
			vbar.Name = "Mark"
		end
		mk("TextLabel", {
			BackgroundTransparency = 1,
			Position = UDim2.new(0, 0, 0, 32),
			Size = UDim2.new(1, 0, 0, 14),
			Font = Enum.Font.Gotham,
			TextSize = 10,
			TextColor3 = PAL.faint,
			Text = emptyText or "框选方块 · 自动按动作分组",
		}, box)
		list.CanvasSize = UDim2.new(0, 0, 0, 0)
		if State.listFade then State.listFade.Visible = false end
		return
	end

	local y = 4
	for i, a in ipairs(order) do
		local n = groups[a] and #groups[a] or 0
		local chipX = UI.rowW - UI.chipW - 8
		local countW = 34
		local countX = chipX - 6 - countW
		local nameW = countX - 32 - 14
		local row = mk("Frame", {
			Name = "Row_" .. tostring(i),
			Position = UDim2.new(0, 0, 0, y),
			Size = UDim2.new(0, UI.rowW, 0, UI.rowH),
			BackgroundColor3 = PAL.row,
			BackgroundTransparency = 0.1,
			BorderSizePixel = 0,
		}, list)
		corner(row, 8)

		mk("TextLabel", {
			BackgroundTransparency = 1,
			Position = UDim2.new(0, 10, 0, 0),
			Size = UDim2.new(0, 20, 0, UI.rowH),
			Font = Enum.Font.Code,
			TextSize = 8,
			TextColor3 = PAL.faint,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = string.format("%02d", i),
		}, row)

		mk("TextLabel", {
			BackgroundTransparency = 1,
			Position = UDim2.new(0, 32, 0, 0),
			Size = UDim2.new(0, nameW, 0, UI.rowH),
			Font = Enum.Font.Gotham,
			TextSize = UI.nameSize,
			TextColor3 = PAL.text,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = actionLabel(a),
			TextTruncate = Enum.TextTruncate.AtEnd,
		}, row)

		mk("TextLabel", {
			BackgroundTransparency = 1,
			Position = UDim2.new(0, countX, 0, 0),
			Size = UDim2.new(0, countW, 0, UI.rowH),
			Font = Enum.Font.Code,
			TextSize = 9,
			TextColor3 = PAL.sub,
			TextXAlignment = Enum.TextXAlignment.Right,
			Text = "×" .. tostring(n),
		}, row)

		if isManual(a) then
			local d = mk("Frame", {
				AnchorPoint = Vector2.new(0, 0.5),
				Position = UDim2.new(0, countX - 10, 0.5, 0),
				Size = UDim2.new(0, 4, 0, 4),
				BackgroundColor3 = PAL.accent2,
				BackgroundTransparency = 0.35,
				BorderSizePixel = 0,
			}, row)
			corner(d, 2)
		end

		local chip = mk("TextButton", {
			Name = "Key",
			Position = UDim2.new(0, chipX, 0, (UI.rowH - UI.chipH) / 2),
			Size = UDim2.new(0, UI.chipW, 0, UI.chipH),
			BackgroundColor3 = Color3.fromRGB(26, 30, 38),
			BorderSizePixel = 0,
			AutoButtonColor = false,
			Text = "",
			ClipsDescendants = true,
		}, row)
		corner(chip, 7)
		stroke(chip, PAL.line, 0.9, 1)
		mk("Frame", {
			BackgroundColor3 = PAL.text,
			BackgroundTransparency = 0.82,
			BorderSizePixel = 0,
			Position = UDim2.new(0, 3, 0, 2),
			Size = UDim2.new(1, -6, 0, 1),
		}, chip)
		local legend = mk("TextLabel", {
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 1, 0),
			Font = Enum.Font.GothamBold,
			TextSize = UI.chipSize,
			TextColor3 = PAL.accent,
			Text = keyLabel(KeyMap[a]),
			TextTruncate = Enum.TextTruncate.AtEnd,
		}, chip)

		local action = a
		chip.MouseEnter:Connect(function()
			tw(chip, { BackgroundColor3 = Color3.fromRGB(34, 39, 48) }, EASE_SOFT)
		end)
		chip.MouseLeave:Connect(function()
			tw(chip, { BackgroundColor3 = Color3.fromRGB(26, 30, 38) }, EASE_SOFT)
		end)
		chip.MouseButton1Down:Connect(function()
			TweenService:Create(chip, EASE_IN, {
				Position = UDim2.new(0, chipX, 0, (UI.rowH - UI.chipH) / 2 + 1),
			}):Play()
		end)
		chip.MouseButton1Up:Connect(function()
			TweenService:Create(chip, EASE_SNAP, {
				Position = UDim2.new(0, chipX, 0, (UI.rowH - UI.chipH) / 2),
			}):Play()
		end)

		chip.Activated:Connect(function()
			if State.busy or State.manualLock then return end
			local function applyKey(name)
				if name == nil then return end
				KeyMap[action] = name
				saveKey(action, name, true)
				refreshUi()
			end
			if mobile() then
				openKeyInput(action, applyKey)
			else
				promptKey(action, applyKey)
			end
		end)

		row.MouseEnter:Connect(function()
			tw(row, { BackgroundColor3 = Color3.fromRGB(28, 32, 41) }, EASE_SOFT)
		end)
		row.MouseLeave:Connect(function()
			tw(row, { BackgroundColor3 = PAL.row }, EASE_SOFT)
		end)

		revealRow(row, y, i)
		State.rows[i] = row
		y = y + UI.rowH + UI.rowGap
	end

	list.CanvasSize = UDim2.new(0, 0, 0, y)
	if State.listFade then
		State.listFade.Visible = y > UI.listH
	end
end

-- ------------------------- 刷新 -------------------------

function refreshUi()
	if not State.gui then return end

	local count = selectedCount()
	local ctrl = pickController()
	setController(ctrl)
	local groups, order, nodeCount, _emptyBlocks, skipped = collectGroups(ctrl, true)
	local readyNodeCount = nodeCount
	if ctrl and not isSeatTagged(ctrl) then
		-- 非驾驶座仍然允许「连接」，只是不带键位；动作组列表保持空。
		local _g, _o, rawCount = collectGroups(ctrl, false)
		readyNodeCount = rawCount
	end
	local emptyText = "框选方块 · 自动按动作分组"
	if not ctrl then
		emptyText = "先框选驾驶座（SeatInput）"
	elseif not isSeatTagged(ctrl) then
		emptyText = "非驾驶座 · 只连接不改键"
	elseif #order == 0 and skipped > 0 then
		emptyText = "只选到逻辑门 / 延迟互联 · 不能改键"
	elseif skipped > 0 then
		emptyText = "已跳过 " .. tostring(skipped) .. " 处非驾驶座互联"
	end

	if State.lastCount ~= nil and count ~= State.lastCount then
		popDelta(count - State.lastCount)
	end
	State.lastCount = count

	setNumber(State.countLabel, count, PAL.text)
	setNumber(State.statGroups, #order, PAL.text)
	-- 非驾驶座动作组不显示可改键项，但 BIND 仍显示原始连接数，方便确认选区没连错；
	-- 驾驶座则只统计可改键的 Bind（下游逻辑互联不计入）。
	local statBinds = nodeCount
	if ctrl and not isSeatTagged(ctrl) then statBinds = readyNodeCount end
	setNumber(State.statBinds, statBinds, PAL.accent2)

	if State.ctrlLabel then
		if ctrl then
			local name = tostring(ctrl.Name)
			State.ctrlLabel.Text = clip(name, UI.mobile and 14 or 20)
			State.ctrlLabel.TextColor3 = PAL.ctrl
		else
			State.ctrlLabel.Text = "未选择"
			State.ctrlLabel.TextColor3 = PAL.faint
		end
	end

	if State.ctrlTag then
		if ctrl and not UI.mobile then
			State.ctrlTag.Visible = true
			local tagText = "SWITCH"
			local col = PAL.accent
			if isSeatTagged(ctrl) then
				tagText = "SEAT"
				col = PAL.ctrl
			elseif isB2(ctrl) then
				tagText = "B2"
				col = PAL.warn
			end
			State.ctrlTagLabel.Text = tagText
			State.ctrlTagLabel.TextColor3 = col
			State.ctrlTag.BackgroundColor3 = col
			if State.ctrlTagStroke then State.ctrlTagStroke.Color = col end
		else
			State.ctrlTag.Visible = false
		end
	end

	if State.miniLabel then
		State.miniLabel.Text = fmt2(count)
	end

	paintSwitch(State.swBox, State.boxOn)
	paintSwitch(State.swAuto, State.autoKey)

	local ready = (count > 1) and ctrl ~= nil and readyNodeCount > 0
	State.btnReady = ready
	local busy = State.busy or (State.manualLock and "connect" or nil)

	if State.btnConnect then
		local lbl = State.btnConnectLabel
		local arrow = State.btnConnectArrow
		local dots = State.btnDots
		if busy == "connect" then
			if lbl then lbl.Text = "连接中" end
			if arrow then arrow.Visible = false end
			if State.btnVeil then State.btnVeil.BackgroundTransparency = 0.02 end
			if dots then
				for _, d in ipairs(dots) do d.Visible = true end
			end
		else
			if lbl then
				lbl.Text = ready and ("连接 · " .. tostring(count)) or "连接"
				TweenService:Create(lbl, EASE_SOFT, {
					TextColor3 = ready and Color3.fromRGB(6, 16, 22) or PAL.faint,
				}):Play()
			end
			if arrow then arrow.Visible = ready end
			if State.btnVeil then
				tw(State.btnVeil, { BackgroundTransparency = ready and 1 or 0.02 }, EASE_SNAP)
			end
			if dots then
				for _, d in ipairs(dots) do d.Visible = false end
			end
		end
	end

	if State.btnUnbindLabel then
		State.btnUnbindLabel.Text = (busy == "unbind") and "解除中" or "解除"
		State.btnUnbindLabel.TextColor3 = (busy == "unbind") and PAL.faint or PAL.danger
	end

	if State.footer then
		local hint = statusHint()
		if ctrl and not isSeatTagged(ctrl) then
			hint = "非驾驶座：只连接，不改键位"
		elseif skipped > 0 then
			hint = "已跳过 " .. tostring(skipped) .. " 处非驾驶座互联"
		end
		if busy == "connect" then
			hint = "正在提交，等服务器回包…"
		elseif busy == "unbind" then
			hint = "正在解除并核对 Beam…"
		end
		if State.footer.Text ~= hint then
			State.footer.Text = hint
			State.footer.TextTransparency = 1
			tw(State.footer, { TextTransparency = 0 }, EASE_SOFT)
		end
	end

	if State.btnSheen and ready and not State.wasReady then
		local sh = State.btnSheen
		if State.btnConnect then
			State.sheenToken = (State.sheenToken or 0) + 1
			local token = State.sheenToken
			sh.Visible = true
			sh.Position = UDim2.new(0, -20, 0, -6)
			sh.BackgroundTransparency = 0.5
			tw(sh, {
				Position = UDim2.new(0, UI.primW + 20, 0, -6),
				BackgroundTransparency = 1,
			}, TweenInfo.new(0.65, Enum.EasingStyle.Quad, Enum.EasingDirection.Out))
			task.delay(0.7, function()
				if token ~= State.sheenToken then return end
				pcall(function() sh.Visible = false end)
			end)
		end
	end
	State.wasReady = ready

	local sig = "H:" .. emptyText .. "|S:" .. tostring(skipped) .. "|"
	for _, a in ipairs(order) do
		sig = sig .. a .. ":" .. tostring(groups[a] and #groups[a] or 0)
			.. ":" .. tostring(KeyMap[a]) .. ":" .. tostring(isManual(a)) .. ";"
	end
	if State.list and (sig ~= State.sig or not State.sigBuilt) then
		State.sig = sig
		State.sigBuilt = true
		rebuildList(order, groups, emptyText)
	end
end

-- ------------------------- 开场面 -------------------------
-- playIntro 要用 computeScale，所以实体定义放到它后面；这里只留前向声明。

local playIntro

-- ------------------------- 尺寸 / 定位 -------------------------

local function computeScale()
	local cam = curCam()
	local vp = cam and cam.ViewportSize or Vector2.new(1280, 720)
	if UI.mobile then
		return math.clamp(math.min((vp.X - 16) / UI.w, (vp.Y - 56) / UI.h), 0.70, 0.98)
	end
	return math.clamp(math.min((vp.X - 40) / UI.w, (vp.Y - 72) / UI.h), 0.78, 1.06)
end

local function placeDock()
	if not State.dock then return end
	if UI.mobile then
		State.dock.AnchorPoint = Vector2.new(0, 0)
		State.dock.Position = UDim2.new(0, 8, 0, 8)
	else
		State.dock.AnchorPoint = Vector2.new(0, 0.5)
		State.dock.Position = UDim2.new(0, 12, 0.5, 0)
	end
	if State.mini then
		State.mini.AnchorPoint = State.dock.AnchorPoint
		State.mini.Position = State.dock.Position
		if State.miniScale then State.miniScale.Scale = math.max(0.82, computeScale() * 0.96) end
	end
	if State.uiScale then State.uiScale.Scale = computeScale() end
end

-- 装备 / 展开时的一次开场面：面板轻微放大 + 文字按 Y 分桶依次亮起 + 分隔线画出来
playIntro = function()
	local dock = State.dock
	if not dock or not dock.Visible then return end
	State.introToken = (State.introToken or 0) + 1
	local token = State.introToken

	local baseScale = computeScale()
	if State.uiScale then
		State.uiScale.Scale = baseScale * 0.985
		tw(State.uiScale, { Scale = baseScale }, EASE_BACK)
	end
	dock.BackgroundTransparency = 0.18
	tw(dock, { BackgroundTransparency = 0.03 },
		TweenInfo.new(0.5, Enum.EasingStyle.Quart, Enum.EasingDirection.Out))

	if State.edgeRail then
		State.edgeRail.Size = UDim2.new(0, 2, 0, 18)
		tw(State.edgeRail, { Size = UDim2.new(0, 2, 0, UI.h - 26) },
			TweenInfo.new(0.62, Enum.EasingStyle.Quart, Enum.EasingDirection.Out))
	end
	if State.hair1 then
		State.hair1.Size = UDim2.new(0, 0, 0, 1)
		tw(State.hair1, { Size = UDim2.new(0, UI.w - UI.pad * 2, 0, 1) },
			TweenInfo.new(0.55, Enum.EasingStyle.Quart, Enum.EasingDirection.Out))
	end

	-- 按屏幕 Y 分桶：标题、读数、列表、按钮自上而下依次亮起。
	-- 先把文字统一藏掉；等一帧布局落定后再取 AbsolutePosition，否则首次装备时坐标可能全是 0，
	-- 会退化成“所有字一起亮”，丢掉分层错峰的开场感。
	local texts = {}
	for _, d in ipairs(dock:GetDescendants()) do
		local okText = (d:IsA("TextLabel") or d:IsA("TextButton") or d:IsA("TextBox"))
		if okText and d.Text ~= "" and d.Visible and d.Name ~= "Delta" then
			d.TextTransparency = 1
			texts[#texts + 1] = d
		end
	end
	task.delay(0.03, function()
		if token ~= State.introToken or not dock.Visible then return end
		local dockY = dock.AbsolutePosition.Y
		for i, d in ipairs(texts) do
			if d.Parent and d.Visible then
				local y = d.AbsolutePosition.Y - dockY
				local bucket = math.clamp(math.floor(y / 50), 0, 8)
				task.delay(bucket * 0.032 + (i % 6) * 0.005, function()
					if token ~= State.introToken then return end
					if d.Parent then
						tw(d, { TextTransparency = 0 },
							TweenInfo.new(0.3, Enum.EasingStyle.Quart, Enum.EasingDirection.Out))
					end
				end)
			end
		end
	end)
end

-- ------------------------- 构建 -------------------------

setBusy = function(kind)
	State.busyToken = (State.busyToken or 0) + 1
	State.busy = kind
	if State.gui then refreshUi() end
end

State.buildLogMenu = function(dock)
	local menuW, menuH = 152, 74

	local pill = dock:FindFirstChild("Version")
	if pill then
		local hit = mk("TextButton", {
			Name = "VersionHit",
			Size = UDim2.new(1, 0, 1, 0),
			BackgroundTransparency = 1,
			AutoButtonColor = false,
			Text = "",
			ZIndex = 32,
		}, pill)
		hit.Activated:Connect(function()
			if State.toggleLogMenu then
				State.toggleLogMenu()
			end
		end)
		hit.MouseEnter:Connect(function()
			tw(pill, { BackgroundTransparency = 0.88 }, EASE_SOFT)
		end)
		hit.MouseLeave:Connect(function()
			tw(pill, { BackgroundTransparency = 0.94 }, EASE_SOFT)
		end)
	end

	local catcher = mk("TextButton", {
		Name = "LogCatcher",
		Size = UDim2.new(1, 0, 1, 0),
		BackgroundTransparency = 1,
		AutoButtonColor = false,
		Text = "",
		Visible = false,
		ZIndex = 29,
	}, dock)
	State.logCatcher = catcher

	local menu = mk("Frame", {
		Name = "LogMenu",
		Position = UDim2.new(0, UI.verX + UI.verW - menuW, 0, UI.verY + 22),
		Size = UDim2.new(0, menuW, 0, menuH),
		BackgroundColor3 = PAL.card,
		BackgroundTransparency = 0.04,
		BorderSizePixel = 0,
		Visible = false,
		ZIndex = 30,
	}, dock)
	corner(menu, 10)
	stroke(menu, PAL.line, 0.8, 1)
	State.logMenu = menu

	mk("TextLabel", {
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 12, 0, 6),
		Size = UDim2.new(0, 100, 0, 14),
		Font = Enum.Font.GothamBold,
		TextSize = 11,
		TextColor3 = PAL.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "日志",
	}, menu)

	mk("TextLabel", {
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 12, 0, 19),
		Size = UDim2.new(0, 120, 0, 9),
		Font = Enum.Font.Gotham,
		TextSize = 8,
		TextColor3 = PAL.faint,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "仅本脚本输出",
	}, menu)

	local swLog
	swLog = buildToggle(menu, 8, 36, menuW - 16, 28, "日志输出", nil,
		function()
			return State.logOn
		end,
		function(on)
			State.logOn = on
			VERBOSE = on
			pcall(function()
				getgenv().__BABFT_LOG_ON = on
			end)
			paintSwitch(swLog, on)
			if on then
				print("[WrenchPro] 日志输出已开启")
			else
				print("[WrenchPro] 日志输出已关闭")
			end
		end,
		true)
	State.swLog = swLog

	State.toggleLogMenu = function(force)
		local open = force
		if open == nil then
			open = not menu.Visible
		end
		menu.Visible = open
		catcher.Visible = open
		if open then
			paintSwitch(swLog, State.logOn)
		end
	end

	catcher.Activated:Connect(function()
		if State.toggleLogMenu then
			State.toggleLogMenu(false)
		end
	end)
end

local function buildGui()
	local pg = LP:FindFirstChild("PlayerGui")
	if not pg then return end

	local gui = mk("ScreenGui", {
		Name = "WrenchProGui",
		ResetOnSpawn = false,
		DisplayOrder = 180,
		IgnoreGuiInset = false,
		Enabled = false,
		-- 关键：默认 Global 会让 PromptCard(ZIndex 61) 的子标签（默认 ZIndex 1）被卡片底色盖住，
		-- 弹出来就是一块纯黑。Sibling 让子元素在自己的父级内部参与排序。
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	}, pg)
	State.gui = gui
	-- ===== 轮子贴片：贴在轮胎外侧、竖直显示，字随车走、不随镜头转 =====
	State.wheelTags = {}
	State.wheelTagFolder = nil

	State.clearWheelTags = function()
		for m, t in pairs(State.wheelTags) do
			if t.p1 and t.p1.part then pcall(function() t.p1.part:Destroy() end) end
			State.wheelTags[m] = nil
		end
	end

	local function ensureTagFolder()
		local f = State.wheelTagFolder
		if f and f.Parent then return f end
		f = workspace:FindFirstChild("WrenchProWheelTags")
		if not f then
			f = Instance.new("Folder")
			f.Name = "WrenchProWheelTags"
			f.Parent = workspace
		end
		State.wheelTagFolder = f
		return f
	end

	local function makePlate(parent)
		local part = Instance.new("Part")
		part.Name = "WrenchProTag"
		part.Size = Vector3.new(2.6, 2.6, 0.05)
		part.Transparency = 1
		part.Anchored = true
		part.CanCollide = false
		part.CanTouch = false
		part.CanQuery = false
		part.CastShadow = false
		part.Massless = true
		part.Material = Enum.Material.SmoothPlastic
		part.Parent = parent
		local sg = Instance.new("SurfaceGui")
		sg.Name = "Tag"
		sg.Face = Enum.NormalId.Front
		sg.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
		sg.PixelsPerStud = 100
		sg.CanvasSize = Vector2.new(260, 260)
		sg.LightInfluence = 0
		sg.AlwaysOnTop = false
		sg.Parent = part
		local lb = Instance.new("TextLabel")
		lb.Size = UDim2.fromScale(1, 1)
		lb.BackgroundTransparency = 1
		lb.Font = Enum.Font.GothamBlack
		lb.TextScaled = false
		lb.TextSize = 68
		lb.TextWrapped = false
		lb.RichText = true
		lb.TextYAlignment = Enum.TextYAlignment.Center
		lb.TextXAlignment = Enum.TextXAlignment.Center
		lb.TextStrokeTransparency = 0.35
		lb.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
		lb.TextColor3 = Color3.fromRGB(235, 238, 245)
		lb.Text = ""
		lb.Parent = sg
		return { part = part, sg = sg, label = lb }
	end

	local function wheelOuter(m)
		return m:FindFirstChild("OuterPart") or m:FindFirstChildWhichIsA("BasePart", true)
	end

	State.updateWheelTags = function()
		if not State.equipped then
			State.clearWheelTags()
			return
		end
		local char = LP.Character
		local hrp = char and char:FindFirstChild("HumanoidRootPart")
		local pos = hrp and hrp.Position or nil
		local ref = State._wheelRef
		local isSeat = ref ~= nil and State._wheelSeat == ref
		local bestD = 140
		if ref and (not ref.Parent or (pos and (ref:GetPivot().Position - pos).Magnitude > 140)) then
			ref = nil
			State._wheelRef = nil
			State._wheelSeat = nil
			State._tagLastCount = nil
		end
		pcall(function()
			for _, m in ipairs(CollectionService:GetTagged("SeatInput")) do
				if m and m:IsA("Model") and m.Parent then
					local d = pos and (m:GetPivot().Position - pos).Magnitude or 0
					if d < bestD then ref, bestD, isSeat = m, d, true end
				end
			end
		end)
		if not ref then
			bestD = 140
			pcall(function()
				for _, m in ipairs(CollectionService:GetTagged("Wheel")) do
					if m and m:IsA("Model") and m.Parent and type(m:GetAttribute("SpinFactor")) == "number" then
						local d = pos and (m:GetPivot().Position - pos).Magnitude or 0
						if d < bestD then ref, bestD = m, d end
					end
				end
			end)
		end
		if not ref then
			-- 全树兜底只在标签查不到时用，并且最多 3 秒扫一次；大建造里 0.6 秒扫一遍会周期性卡顿。
			if not State._tagFallbackAt or os.clock() - State._tagFallbackAt >= 3 then
				State._tagFallbackAt = os.clock()
				pcall(function()
					local blocks = workspace:FindFirstChild("Blocks")
					if not blocks then return end
					bestD = 140
					for _, m in ipairs(blocks:GetDescendants()) do
						if m:IsA("Model") and m.Parent and type(m:GetAttribute("SpinFactor")) == "number" then
							local d = pos and (m:GetPivot().Position - pos).Magnitude or 0
							if d < bestD then ref, bestD = m, d end
						end
					end
				end)
			end
		end
		if not ref then
			State.clearWheelTags()
			if not State._tagNoRefAt or os.clock() - State._tagNoRefAt > 3 then
				State._tagNoRefAt = os.clock()
				logv("[WrenchTag] 附近没有座位/轮子")
			end
			return
		end
		State._tagNoRefAt = nil
		State._wheelRef = ref
		State._wheelSeat = isSeat and ref or nil
		local cp = ref:GetPivot()
		local folder = ref.Parent
		local list = {}
		if folder then
			for _, d in ipairs(folder:GetChildren()) do
				if d:IsA("Model") and type(d:GetAttribute("SpinFactor")) == "number" then
					table.insert(list, d)
				end
			end
		end
		if #list == 0 then list = { ref } end
		if State._tagLastCount ~= #list then
			State._tagLastCount = #list
			logv(string.format("[WrenchTag] 参考=%s 轮=%d", ref.Name, #list))
		end
		local keep = {}
		for _, m in ipairs(list) do
			keep[m] = true
			local t = State.wheelTags[m]
			if not t then
				t = { p1 = makePlate(ensureTagFolder()) }
				State.wheelTags[m] = t
			end
			local n = string.lower(m.Name)
			local grp = string.find(n, "front", 1, true) and "前" or (string.find(n, "back", 1, true) and "后" or "中")
			if #list == 1 then grp = "轮" end
			local side = ""
			if #list > 1 then
				side = ((m:GetPivot().Position - cp.Position):Dot(cp.RightVector) >= 0) and "右" or "左"
			end
			local sf = m:GetAttribute("SpinFactor")
			local hinge = m:FindFirstChildWhichIsA("HingeConstraint", true)
			local att = hinge and hinge.Attachment0
			local outer = wheelOuter(m)
			local axle = att and att.WorldAxis or (outer and outer.CFrame.RightVector) or cp.RightVector
			local p = nil
			if type(sf) == "number" then
				p = (axle * sf):Dot(cp.UpVector:Cross(cp.LookVector))
			end
			local drive
			if p == nil then
				drive = '<font color="#93A0B4">?</font>'
			elseif math.abs(p) <= 0.3 then
				drive = '<font color="#93A0B4">↔ 侧向</font>'
			elseif p > 0 then
				drive = '<font color="#70E890">↑ 前转</font>'
			else
				drive = '<font color="#F07070">↓ 后转</font>'
			end
			local hasSteer = false
			for _, it in ipairs(bindNodesOf(m)) do
				local an = it.action
				if an == "Left" or an == "Right" or an == "LeftTurn" or an == "RightTurn" then
					hasSteer = true
				end
			end
			local steer = ""
			if hasSteer then
				local kl = KeyMap.Left or KeyMap.LeftTurn or "A"
				local kr = KeyMap.Right or KeyMap.RightTurn or "D"
				if p and math.abs(p) > 0.3 then
					if p > 0 then
						steer = string.format('<font color="#70C0FF">%s←</font><font color="#FFB050">%s→</font>', kl, kr)
					else
						steer = string.format('<font color="#FFB050">%s→</font><font color="#70C0FF">%s←</font>', kl, kr)
					end
				else
					steer = '<font color="#93A0B4">?</font>'
				end
			end
			local mark = State.sel[m] and "▶" or ""
			local text = string.format('<font color="#A8B8CE">%s%s%s</font>\n%s\n%s', mark, grp, side, drive, steer)
			local plate = t.p1
			plate.sg.Enabled = true
			plate.label.Text = text
		end
		for m, t in pairs(State.wheelTags) do
			if not keep[m] then
				if t.p1 then pcall(function() t.p1.part:Destroy() end) end
				State.wheelTags[m] = nil
			end
		end
	end

	State.updateWheelTagCFrames = function()
		if not State.equipped or not State.wheelTags then return end
		local ref = State._wheelRef
		if not ref or not ref.Parent then return end
		local cp = ref:GetPivot()
		-- 参考物有时是轮子而不是座位：轮子自己会转，不能拿它的枢轴当车体朝向；
		-- 有 ControllerRef 时优先借控制器（座位/开关）的枢轴来定车头方向。
		local cref = ref:FindFirstChild("ControllerRef")
		local ctrl = cref and cref.Value
		if ctrl and not ctrl:IsA("Model") then ctrl = ownerModel(ctrl) end
		if ctrl and ctrl.Parent then cp = ctrl:GetPivot() end
		local carUp = cp.UpVector
		local carFwd = cp.LookVector
		for m, t in pairs(State.wheelTags) do
			if m.Parent and t.p1 and t.p1.part.Parent then
				local outer = wheelOuter(m)
				if outer then
					local ext = outer.Size
					local radius = math.max(ext.X, math.max(ext.Y, ext.Z)) * 0.5
					-- v1.57：贴片放回轮胎后侧，沿车头方向往车尾推，不再沿车侧向贴到轮子侧面。
					-- 正面朝车尾：从驾驶位 / 车尾方向看，文字是正的；左右轮都用同一套前后轴。
					local at = outer.Position - carFwd * (radius + 0.06)
					t.p1.part.CFrame = CFrame.lookAt(at, at - carFwd, carUp)
				end
			end
		end
		end

	-- 整层 UI 的淡入淡出容器：CanvasGroup 支持把整棵子树当作一张纹理做 GroupTransparency。
	-- 卸下扳手时用它做 0.2s 的退场，不再直接 gui.Enabled = false 硬切。
	local uiFade = mk("CanvasGroup", {
		Name = "UIFade",
		Size = UDim2.new(1, 0, 1, 0),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		GroupTransparency = 0,
		ZIndex = 1,
	}, gui)
	State.uiFade = uiFade
	-- CanvasGroup 若是默认吞输入，会把框选的 UIS 输入变成 gameProcessed；显式关掉。
	pcall(function() uiFade.Active = false end)

	local root = mk("Frame", {
		Name = "Root",
		Size = UDim2.new(1, 0, 1, 0),
		BackgroundTransparency = 1,
	}, uiFade)
	State.root = root

	-- 框选带单独放一个 IgnoreGuiInset 的 Gui：鼠标 / 触摸坐标都含顶栏，
	-- 留在主 Gui 里会整体偏一条顶栏高度，底部还会被 inset 裁掉。
	State.boxGui = mk("ScreenGui", {
		Name = "WrenchProBand",
		ResetOnSpawn = false,
		DisplayOrder = 190,
		IgnoreGuiInset = true,
		Enabled = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	}, pg)

	State.dockWidth = UI.w
	State.dockHeight = UI.h

	local dock = mk("Frame", {
		Name = "Dock",
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 12, 0.5, 0),
		Size = UDim2.new(0, UI.w, 0, UI.h),
		BackgroundColor3 = Color3.fromRGB(13, 15, 19),
		BackgroundTransparency = 0.03,
		BorderSizePixel = 0,
		ClipsDescendants = true,
	}, root)
	State.dock = dock
	corner(dock, 16)
	stroke(dock, PAL.line, 0.87, 1)
	grad(dock, ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(17, 19, 24)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(11, 13, 17)),
	}), 90)

	State.uiScale = mk("UIScale", { Name = "Scale", Scale = computeScale() }, dock)

	-- 左侧 2px 渐变边缘轨：整块面板的“电源线”
	local edge = mk("Frame", {
		Name = "Edge",
		Position = UDim2.new(0, 0, 0, 13),
		Size = UDim2.new(0, 2, 0, UI.h - 26),
		BackgroundColor3 = PAL.accent,
		BorderSizePixel = 0,
		ZIndex = 2,
	}, dock)
	State.edgeRail = edge
	grad(edge, ColorSequence.new({
		ColorSequenceKeypoint.new(0, PAL.accent2),
		ColorSequenceKeypoint.new(1, PAL.accent),
	}), 90, NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(0.16, 0.35),
		NumberSequenceKeypoint.new(0.72, 0.45),
		NumberSequenceKeypoint.new(1, 1),
	}))

	-- 顶部环境光：1px，中间略亮
	local top = mk("Frame", {
		Position = UDim2.new(0, 16, 0, 0),
		Size = UDim2.new(0, UI.w - 32, 0, 1),
		BackgroundColor3 = PAL.text,
		BorderSizePixel = 0,
	}, dock)
	grad(top, ColorSequence.new(PAL.text), 0, NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(0.5, 0.74),
		NumberSequenceKeypoint.new(1, 1),
	}))

	-- 标题区
	local dot = mk("Frame", {
		Name = "Live",
		Position = UDim2.new(0, UI.pad, 0, UI.titleY + 15),
		Size = UDim2.new(0, 6, 0, 6),
		BackgroundColor3 = PAL.accent,
		BackgroundTransparency = 0.05,
		BorderSizePixel = 0,
	}, dock)
	corner(dot, 3)
	TweenService:Create(dot,
		TweenInfo.new(2.4, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
		{ BackgroundTransparency = 0.42 }):Play()

	mk("TextLabel", {
		Name = "Title",
		BackgroundTransparency = 1,
		Position = UDim2.new(0, UI.pad + 12, 0, UI.titleY),
		Size = UDim2.new(0, UI.w - UI.pad - 100, 0, 22),
		Font = Enum.Font.GothamBlack,
		TextSize = UI.titleSize,
		TextColor3 = PAL.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "扳手 PRO",
	}, dock)

	mk("TextLabel", {
		Name = "Micro",
		BackgroundTransparency = 1,
		Position = UDim2.new(0, UI.pad + 12, 0, UI.microY),
		Size = UDim2.new(0, 180, 0, 10),
		Font = Enum.Font.Code,
		TextSize = 8,
		TextColor3 = PAL.faint,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = spread("BATCH BIND"),
	}, dock)

	local pill = mk("Frame", {
		Name = "Version",
		Position = UDim2.new(0, UI.verX, 0, UI.verY),
		Size = UDim2.new(0, UI.verW, 0, 18),
		BackgroundColor3 = PAL.accent,
		BackgroundTransparency = 0.94,
		BorderSizePixel = 0,
	}, dock)
	corner(pill, 9)
	stroke(pill, PAL.accent, 0.66, 1)
	mk("TextLabel", {
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 1, 0),
		Font = Enum.Font.Code,
		TextSize = 9,
		TextColor3 = PAL.accent,
		Text = "v" .. VERSION,
	}, pill)

	local collapse = mk("TextButton", {
		Name = "Collapse",
		Position = UDim2.new(0, UI.colX, 0, UI.colY),
		Size = UDim2.new(0, 22, 0, 22),
	    BackgroundTransparency = 1,
		AutoButtonColor = false,
		Font = Enum.Font.GothamBold,
		TextSize = 15,
		TextColor3 = PAL.sub,
		Text = "‹",
	}, dock)
	collapse.Activated:Connect(function() collapseDock() end)
	collapse.MouseEnter:Connect(function() tw(collapse, { TextColor3 = PAL.text }, EASE_SOFT) end)
	collapse.MouseLeave:Connect(function() tw(collapse, { TextColor3 = PAL.sub }, EASE_SOFT) end)

	State.hair1 = hairline(dock, UI.pad, UI.hair1, UI.w - UI.pad * 2, 0.9)

	-- 主读数
	local heroLabelY = math.max(UI.heroY - 8, UI.hair1 + 2)
	local railY = UI.hair1 + 2
	local railH = UI.heroY + UI.railH - railY
	grad(mk("Frame", {
		Position = UDim2.new(0, UI.pad, 0, railY),
		Size = UDim2.new(0, 2, 0, railH),
		BackgroundColor3 = PAL.accent,
		BorderSizePixel = 0,
	}, dock), ColorSequence.new({
		ColorSequenceKeypoint.new(0, PAL.accent),
		ColorSequenceKeypoint.new(1, PAL.accent2),
	}), 90)

	mk("TextLabel", {
		BackgroundTransparency = 1,
		Position = UDim2.new(0, UI.pad + 12, 0, heroLabelY),
		Size = UDim2.new(0, 80, 0, 14),
		Font = Enum.Font.Gotham,
		TextSize = 9,
		TextColor3 = PAL.sub,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "选中",
	}, dock)

	State.countLabel = mk("TextLabel", {
		Name = "Count",
		BackgroundTransparency = 1,
		Position = UDim2.new(0, UI.numX, 0, UI.numY),
		Size = UDim2.new(0, 110, 0, UI.numH),
		Font = Enum.Font.GothamBlack,
		TextSize = UI.numSize,
		TextColor3 = PAL.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		Text = "00",
	}, dock)

	if UI.unitY then
		mk("TextLabel", {
			BackgroundTransparency = 1,
			Position = UDim2.new(0, UI.pad + 12, 0, UI.unitY),
			Size = UDim2.new(0, 60, 0, 10),
			Font = Enum.Font.Code,
			TextSize = 7,
			TextColor3 = PAL.faint,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = spread("BLOCKS"),
		}, dock)
	end

	mk("Frame", {
		Position = UDim2.new(0, UI.divX, 0, UI.heroY + 2),
		Size = UDim2.new(0, 1, 0, UI.railH - 4),
		BackgroundColor3 = PAL.text,
		BackgroundTransparency = 0.88,
		BorderSizePixel = 0,
	}, dock)

	mk("TextLabel", {
		BackgroundTransparency = 1,
		Position = UDim2.new(0, UI.sideX, 0, UI.sideLabelY),
		Size = UDim2.new(0, 60, 0, 14),
		Font = Enum.Font.Gotham,
		TextSize = 9,
		TextColor3 = PAL.sub,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "动作组",
	}, dock)
	State.statGroups = mk("TextLabel", {
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(0, UI.w - UI.pad, 0, UI.sideY),
		Size = UDim2.new(0, 70, 0, UI.sideH),
		Font = Enum.Font.GothamBold,
		TextSize = UI.sideSize,
		TextColor3 = PAL.faint,
		TextXAlignment = Enum.TextXAlignment.Right,
		Text = "0",
	}, dock)

	local sideHairY = UI.side2Y - 4
	mk("Frame", {
		Position = UDim2.new(0, UI.sideX, 0, sideHairY),
		Size = UDim2.new(0, UI.w - UI.pad - UI.sideX, 0, 1),
		BackgroundColor3 = PAL.text,
		BackgroundTransparency = 0.9,
		BorderSizePixel = 0,
	}, dock)

	mk("TextLabel", {
		BackgroundTransparency = 1,
		Position = UDim2.new(0, UI.sideX, 0, UI.side2LabelY),
		Size = UDim2.new(0, 60, 0, 12),
		Font = Enum.Font.Code,
		TextSize = 7,
		TextColor3 = PAL.faint,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = spread("BIND"),
	}, dock)
	State.statBinds = mk("TextLabel", {
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(0, UI.w - UI.pad, 0, UI.side2Y),
		Size = UDim2.new(0, 70, 0, UI.sideH),
		Font = Enum.Font.GothamBold,
		TextSize = UI.sideSize,
		TextColor3 = PAL.faint,
		TextXAlignment = Enum.TextXAlignment.Right,
		Text = "0",
	}, dock)

	-- 控制器
	if UI.mobile then
		mk("TextLabel", {
			BackgroundTransparency = 1,
			Position = UDim2.new(0, UI.pad, 0, UI.ctrlLabelY + 2),
			Size = UDim2.new(0, 40, 0, 12),
			Font = Enum.Font.Gotham,
			TextSize = 9,
			TextColor3 = PAL.sub,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = "控制器",
		}, dock)
		State.ctrlLabel = mk("TextLabel", {
			BackgroundTransparency = 1,
			Position = UDim2.new(0, UI.pad + 42, 0, UI.ctrlY),
			Size = UDim2.new(0, UI.w - UI.pad * 2 - 42 - 58, 0, 16),
			Font = Enum.Font.GothamMedium,
			TextSize = 12,
			TextColor3 = PAL.faint,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = "未选择",
			TextTruncate = Enum.TextTruncate.AtEnd,
		}, dock)
	else
		mk("TextLabel", {
			BackgroundTransparency = 1,
			Position = UDim2.new(0, UI.pad, 0, UI.ctrlLabelY),
			Size = UDim2.new(0, 40, 0, 12),
			Font = Enum.Font.Gotham,
			TextSize = 9,
			TextColor3 = PAL.sub,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = "控制器",
		}, dock)
		State.ctrlLabel = mk("TextLabel", {
			BackgroundTransparency = 1,
			Position = UDim2.new(0, UI.pad + 42, 0, UI.ctrlY),
			Size = UDim2.new(0, UI.w - UI.pad * 2 - 42 - 58, 0, 18),
			Font = Enum.Font.GothamMedium,
			TextSize = 12,
			TextColor3 = PAL.faint,
			TextXAlignment = Enum.TextXAlignment.Left,
			Text = "未选择",
			TextTruncate = Enum.TextTruncate.AtEnd,
		}, dock)
	end

	State.ctrlTag = mk("Frame", {
		Name = "CtrlTag",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -UI.pad, 0, UI.ctrlY - 5),
		Size = UDim2.new(0, 50, 0, 18),
		BackgroundColor3 = PAL.ctrl,
		BackgroundTransparency = 0.9,
		BorderSizePixel = 0,
		Visible = false,
	}, dock)
	corner(State.ctrlTag, 5)
	State.ctrlTagStroke = stroke(State.ctrlTag, PAL.ctrl, 0.55, 1)
	State.ctrlTagLabel = mk("TextLabel", {
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 1, 0),
		Font = Enum.Font.Code,
		TextSize = 8,
		TextColor3 = PAL.ctrl,
		Text = "SEAT",
	}, State.ctrlTag)

	hairline(dock, UI.pad, UI.hair2, UI.w - UI.pad * 2, 0.9)

	-- 动作组标题
	mk("TextLabel", {
		BackgroundTransparency = 1,
		Position = UDim2.new(0, UI.pad, 0, UI.secY),
		Size = UDim2.new(0, 100, 0, 14),
		Font = Enum.Font.GothamBold,
		TextSize = 11,
		TextColor3 = PAL.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "动作组",
	}, dock)
	if not UI.mobile then
		mk("TextLabel", {
			BackgroundTransparency = 1,
			Position = UDim2.new(1, -UI.pad - 120, 0, UI.secY + 1),
			Size = UDim2.new(0, 120, 0, 12),
			Font = Enum.Font.Gotham,
			TextSize = 9,
			TextColor3 = PAL.faint,
			TextXAlignment = Enum.TextXAlignment.Right,
			Text = "点键帽单独改键",
		}, dock)
	end

	-- 列表
	local list = mk("ScrollingFrame", {
		Name = "List",
		Position = UDim2.new(0, UI.pad, 0, UI.listY),
		Size = UDim2.new(0, UI.rowW, 0, UI.listH),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		CanvasSize = UDim2.new(0, 0, 0, 0),
		ScrollBarThickness = 0,
		ScrollingEnabled = true,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		ClipsDescendants = true,
	}, dock)
	State.list = list

	State.listFade = mk("Frame", {
		Name = "ListFade",
		Position = UDim2.new(0, UI.pad, 0, UI.listY + UI.listH - 12),
		Size = UDim2.new(0, UI.rowW, 0, 12),
		BackgroundColor3 = Color3.fromRGB(12, 14, 18),
		BackgroundTransparency = 0,
		BorderSizePixel = 0,
		Visible = false,
		ZIndex = 3,
	}, dock)
	grad(State.listFade, ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(12, 14, 18)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(12, 14, 18)),
	}), 90, NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(1, 0.25),
	}))

	-- 开关
	if UI.mobile then
		State.swBox = buildToggle(dock, UI.pad, UI.swY, UI.swW, UI.swRowH, "框选", nil,
			function() return State.boxOn end, function(v)
				if State.busy or State.manualLock then return end
				State.boxOn = v
				refreshUi()
				toast(v and "框选模式开：双指拖出一片" or "框选模式关：只能逐块点", 1.8, "accent")
			end, true)
		State.swAuto = buildToggle(dock, UI.pad + UI.swW + UI.swGap, UI.swY, UI.swW, UI.swRowH,
			"自动键位", nil, function() return State.autoKey end, function(v)
				if State.busy or State.manualLock then return end
				State.autoKey = v
				refreshUi()
				toast(v and "自动键位开：W/S/A/D 一次排好" or "自动键位关：连接时逐个按键", 2, "accent")
			end, true)
	else
		State.swBox = buildToggle(dock, UI.pad, UI.swY, UI.rowW, UI.swRowH, "框选", "BOX SELECT",
			function() return State.boxOn end, function(v)
				if State.busy or State.manualLock then return end
				State.boxOn = v
				refreshUi()
				toast(v and "框选模式开：拖动选一批" or "框选模式关：只能逐块点", 1.8, "accent")
			end, false)
		State.swAuto = buildToggle(dock, UI.pad, UI.swY + UI.swRowH, UI.rowW, UI.swRowH, "自动键位", "AUTO KEY",
			function() return State.autoKey end, function(v)
				if State.busy or State.manualLock then return end
				State.autoKey = v
				refreshUi()
				toast(v and "自动键位开：一键分配 W/S/A/D…" or "自动键位关：连接时逐个按键", 2, "accent")
			end, false)
	end

	-- 主按钮
	local prim = mk("TextButton", {
		Name = "Connect",
		Position = UDim2.new(0, UI.pad, 0, UI.btnY),
		Size = UDim2.new(0, UI.primW, 0, UI.btnH),
		BackgroundColor3 = PAL.accent2,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Text = "",
		ClipsDescendants = true,
	}, dock)
	State.btnConnect = prim
	State.btnScale = mk("UIScale", { Scale = 1 }, prim)
	corner(prim, 10)
	grad(prim, ColorSequence.new({
		ColorSequenceKeypoint.new(0, PAL.accent2),
		ColorSequenceKeypoint.new(1, PAL.accent),
	}), 0)

	mk("Frame", {
		BackgroundColor3 = PAL.text,
		BackgroundTransparency = 0.55,
		BorderSizePixel = 0,
		Position = UDim2.new(0, 12, 0, 0),
		Size = UDim2.new(1, -24, 0, 1),
		ZIndex = 4,
	}, prim)

	State.btnVeil = mk("Frame", {
		Name = "Veil",
		Size = UDim2.new(1, 0, 1, 0),
		BackgroundColor3 = Color3.fromRGB(44, 50, 62),
		BackgroundTransparency = 0.02,
		BorderSizePixel = 0,
		ZIndex = 2,
	}, prim)
	corner(State.btnVeil, 10)

	State.btnSheen = mk("Frame", {
		Name = "Sheen",
		Position = UDim2.new(0, -20, 0, -6),
		Size = UDim2.new(0, 12, 1, 12),
		BackgroundColor3 = PAL.text,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Rotation = 12,
		Visible = false,
		ZIndex = 3,
	}, prim)

	State.btnConnectLabel = mk("TextLabel", {
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 14, 0, 0),
		Size = UDim2.new(1, -52, 1, 0),
		Font = Enum.Font.GothamBlack,
		TextSize = UI.btnText,
		TextColor3 = PAL.faint,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "连接",
		ZIndex = 3,
	}, prim)

	State.btnConnectArrow = mk("TextLabel", {
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, -14, 0.5, 0),
		Size = UDim2.new(0, 18, 0, 18),
		Font = Enum.Font.GothamBold,
		TextSize = 14,
		TextColor3 = Color3.fromRGB(6, 16, 22),
		Text = "›",
		Visible = false,
		ZIndex = 3,
	}, prim)

	State.btnDots = {}
	for i = 1, 3 do
		State.btnDots[i] = mk("Frame", {
			AnchorPoint = Vector2.new(0, 0.5),
			Position = UDim2.new(1, -34 + (i - 1) * 8, 0.5, 0),
			Size = UDim2.new(0, 4, 0, 4),
			BackgroundColor3 = PAL.sub,
			BackgroundTransparency = 0.6,
			BorderSizePixel = 0,
			Visible = false,
			ZIndex = 4,
		}, prim)
		corner(State.btnDots[i], 2)
	end

	local function ripple(btn, sx, sy)
		local scale = (btn.AbsoluteSize.X > 0 and btn.Size.X.Offset > 0)
			and (btn.AbsoluteSize.X / btn.Size.X.Offset) or 1
		local lx = (sx - btn.AbsolutePosition.X) / scale
		local ly = (sy - btn.AbsolutePosition.Y) / scale
		local r = mk("Frame", {
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.new(0, lx, 0, ly),
			Size = UDim2.new(0, 8, 0, 8),
			BackgroundColor3 = PAL.text,
			BackgroundTransparency = 0.55,
			BorderSizePixel = 0,
			ZIndex = 2,
		}, btn)
		corner(r, 40)
		tw(r, {
			Size = UDim2.new(0, 140, 0, 140),
			BackgroundTransparency = 1,
		}, TweenInfo.new(0.55, Enum.EasingStyle.Quart, Enum.EasingDirection.Out))
		task.delay(0.6, function() pcall(function() r:Destroy() end) end)
	end

	prim.MouseButton1Down:Connect(function(x, y)
		if State.btnReady and not State.busy then ripple(prim, x, y) end
	end)

	-- 连接：同步调用 doBind，期间锁住按钮；watchdog 防止 RF 卡死把按钮焊住
	local function runBusy(kind, fn)
		if State.busy or State.manualLock then return end
		State.busyToken = (State.busyToken or 0) + 1
		local token = State.busyToken
		State.submitId = (State.submitId or 0) + 1
		local sid = State.submitId
		State.submitRunning = true
		State.submitKind = kind
		State.busy = kind
		refreshUi()

		if kind == "connect" and State.btnDots then
			task.spawn(function()
				local i = 1
				while State.busyToken == token and State.busy == "connect" do
					for k, d in ipairs(State.btnDots) do
						if d.Parent then
							d.BackgroundTransparency = (k == i) and 0.22 or 0.72
						end
					end
					i = (i % 3) + 1
					task.wait(0.13)
				end
				for _, d in ipairs(State.btnDots) do
					if d.Parent then d.BackgroundTransparency = 0.6 end
				end
			end)
		end

		-- RF 卡住时别把按钮焊死：18 秒后自动放行，等真正回包再补一次刷新
		task.delay(18, function()
			if State.submitId ~= sid or not State.submitRunning then return end
			State.busyToken = (State.busyToken or 0) + 1
			if State.busy == kind then State.busy = nil end
			State.submitRunning = false
			State.submitKind = nil
			refreshUi()
			toast("提交等太久了，按钮先放开；如果游戏里已经连上就别再点", 4, "warn")
		end)

		local ok, err = pcall(fn)
		if not ok then
			warn("[WrenchPro] 界面回调出错：" .. tostring(err))
			toast("内部错误：" .. tostring(err), 3.5, "danger")
		end
		if State.busyToken == token then
			State.busy = nil
			State.busyToken = token + 1
			refreshUi()
		end
		-- 卸载再装备会把 busyToken 推进；这里按 submitId 收自己的锁，
		-- 避免 onEquip 恢复了“连接中”之后，提交结束却因为 token 不同而永远不解锁。
		if State.submitId == sid then
			State.submitRunning = false
			State.submitKind = nil
			if State.busy == kind then
				State.busy = nil
				refreshUi()
			end
		end
	end

	prim.Activated:Connect(function()
		if State.busy or State.manualLock then return end
		runBusy("connect", doBind)
	end)

	prim.MouseEnter:Connect(function()
		if State.btnReady and not State.busy then
			tw(prim, { BackgroundColor3 = PAL.accent }, EASE_SOFT)
			if State.btnScale then tw(State.btnScale, { Scale = 1.012 }, EASE_SOFT) end
		end
	end)
	prim.MouseLeave:Connect(function()
		tw(prim, { BackgroundColor3 = PAL.accent2 }, EASE_SOFT)
		if State.btnScale then tw(State.btnScale, { Scale = 1 }, EASE_SOFT) end
	end)

	-- 次按钮
	local function ghost(x, text, color)
		local btn = mk("TextButton", {
			Name = "Btn_" .. text,
			Position = UDim2.new(0, x, 0, UI.btnY),
			Size = UDim2.new(0, UI.secW, 0, UI.btnH),
			BackgroundColor3 = PAL.text,
			BackgroundTransparency = 0.94,
			BorderSizePixel = 0,
			AutoButtonColor = false,
			Text = "",
		}, dock)
		corner(btn, 10)
		stroke(btn, PAL.line, 0.9, 1)
		local lbl = mk("TextLabel", {
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 1, 0),
			Font = Enum.Font.GothamBold,
			TextSize = UI.smallText,
			TextColor3 = color,
			Text = text,
		}, btn)
		btn.MouseEnter:Connect(function()
			tw(btn, { BackgroundTransparency = 0.88 }, EASE_SOFT)
		end)
		btn.MouseLeave:Connect(function()
			tw(btn, { BackgroundTransparency = 0.94 }, EASE_SOFT)
		end)
		return btn, lbl
	end

	State.btnClear = ghost(UI.pad + UI.primW + UI.secGap, "清空", PAL.sub)
	State.btnClear.Activated:Connect(function()
		if State.busy or State.manualLock then return end
		clearSelection()
		refreshUi()
	end)

	State.btnUnbind, State.btnUnbindLabel = ghost(UI.pad + UI.primW + UI.secGap + UI.secW + UI.secGap, "解除", PAL.danger)
	State.btnUnbind.Activated:Connect(function()
		if State.busy or State.manualLock then return end
		runBusy("unbind", doUnbind)
	end)

	State.footer = mk("TextLabel", {
		Name = "Footer",
		BackgroundTransparency = 1,
		Position = UDim2.new(0, UI.pad, 0, UI.footY),
		Size = UDim2.new(0, UI.w - UI.pad * 2, 0, 14),
		Font = Enum.Font.Gotham,
		TextSize = UI.footSize,
		TextColor3 = PAL.faint,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "拖动框选 → 点「连接」→ 完成",
		TextTruncate = Enum.TextTruncate.AtEnd,
	}, dock)

	-- 折叠脊：竖着的一条，不是横胶囊
	local mini = mk("TextButton", {
		Name = "Mini",
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 12, 0.5, 0),
		Size = UDim2.new(0, 52, 0, 210),
		BackgroundColor3 = Color3.fromRGB(13, 15, 19),
		BackgroundTransparency = 0.04,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Text = "",
		Visible = false,
	}, root)
	State.mini = mini
	corner(mini, 26)
	stroke(mini, PAL.line, 0.88, 1)
	State.miniScale = mk("UIScale", { Scale = 1 }, mini)

	local tile = mk("Frame", {
		Position = UDim2.new(0, 10, 0, 10),
		Size = UDim2.new(0, 32, 0, 32),
		BackgroundColor3 = PAL.accent,
		BorderSizePixel = 0,
	}, mini)
	corner(tile, 9)
	grad(tile, ColorSequence.new({
		ColorSequenceKeypoint.new(0, PAL.accent2),
		ColorSequenceKeypoint.new(1, PAL.accent),
	}), 45)
	mk("TextLabel", {
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 1, 0),
		Font = Enum.Font.GothamBlack,
		TextSize = 14,
		TextColor3 = Color3.fromRGB(6, 16, 22),
		Text = "W",
	}, tile)

	mk("TextLabel", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.new(0.5, 0, 0.5, 0),
		Size = UDim2.new(0, 150, 0, 12),
		BackgroundTransparency = 1,
		Font = Enum.Font.Code,
		TextSize = 9,
		TextColor3 = PAL.sub,
		Text = spread("WRENCH PRO"),
		Rotation = -90,
	}, mini)

	State.miniBadge = mk("Frame", {
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 1, -30),
		Size = UDim2.new(0, 26, 0, 26),
		BackgroundColor3 = PAL.accent,
		BackgroundTransparency = 0.92,
		BorderSizePixel = 0,
	}, mini)
	corner(State.miniBadge, 13)
	stroke(State.miniBadge, PAL.accent, 0.6, 1)
	State.miniLabel = mk("TextLabel", {
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 1, 0),
		Font = Enum.Font.Code,
		TextSize = 9,
		TextColor3 = PAL.accent,
		Text = "00",
	}, State.miniBadge)

	mini.Activated:Connect(function() expandDock() end)
	mini.MouseEnter:Connect(function()
		tw(mini, { BackgroundTransparency = 0.1 }, EASE_SOFT)
	end)
	mini.MouseLeave:Connect(function()
		tw(mini, { BackgroundTransparency = 0.04 }, EASE_SOFT)
	end)

	-- 框选带：屏幕坐标，不在 dock 里；四角括号 + 两个读数胶囊
	State.boxFrame = mk("Frame", {
		Name = "Band",
		BackgroundColor3 = PAL.accent,
		BackgroundTransparency = 0.93,
		BorderSizePixel = 0,
		Visible = false,
		ZIndex = 5,
	}, State.boxGui)
	State.boxStroke = stroke(State.boxFrame, PAL.accent, 0.45, 1)

	State.boxBrackets = {}
	State.bracketLine = function(ax, ay, x, y, w, h)
		local f = mk("Frame", {
			AnchorPoint = Vector2.new(ax, ay),
			Position = UDim2.new(ax, x, ay, y),
			Size = UDim2.new(0, w, 0, h),
			BackgroundColor3 = PAL.accent2,
			BackgroundTransparency = 0.12,
			BorderSizePixel = 0,
			ZIndex = 6,
		}, State.boxFrame)
		State.boxBrackets[#State.boxBrackets + 1] = f
		return f
	end
	State.bracketLine(0, 0, 1, 1, 12, 1)
	State.bracketLine(0, 0, 1, 1, 1, 12)
	State.bracketLine(1, 0, -1, 1, 12, 1)
	State.bracketLine(1, 0, -1, 1, 1, 12)
	State.bracketLine(0, 1, 1, -1, 12, 1)
	State.bracketLine(0, 1, 1, -1, 1, 12)
	State.bracketLine(1, 1, -1, -1, 12, 1)
	State.bracketLine(1, 1, -1, -1, 1, 12)

	State.boxCount = mk("Frame", {
		Name = "CountPill",
		Position = UDim2.new(0, 8, 0, 8),
		Size = UDim2.new(0, 84, 0, 22),
		BackgroundColor3 = PAL.void,
		BackgroundTransparency = 0.86,
		BorderSizePixel = 0,
		Visible = false,
		ZIndex = 6,
	}, State.boxFrame)
	corner(State.boxCount, 6)
	stroke(State.boxCount, PAL.accent, 0.55, 1)
	State.boxCountText = mk("TextLabel", {
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 8, 0, 0),
		Size = UDim2.new(1, -12, 1, 0),
		Font = Enum.Font.GothamBold,
		TextSize = 9,
		TextColor3 = PAL.accent,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "0 块",
		ZIndex = 7,
	}, State.boxCount)

	State.boxDims = mk("Frame", {
		Name = "DimsPill",
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.new(1, -8, 1, -8),
		Size = UDim2.new(0, 92, 0, 20),
		BackgroundColor3 = PAL.void,
		BackgroundTransparency = 0.86,
		BorderSizePixel = 0,
		Visible = false,
		ZIndex = 6,
	}, State.boxFrame)
	corner(State.boxDims, 6)
	stroke(State.boxDims, PAL.accent2, 0.6, 1)
	State.boxDimsText = mk("TextLabel", {
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 1, 0),
		Font = Enum.Font.Code,
		TextSize = 8,
		TextColor3 = PAL.accent2,
		Text = "0 × 0",
		ZIndex = 7,
	}, State.boxDims)

	-- Toast 容器：桌面顶部居中；触摸端放左下、hotbar 上方，避免盖住面板。
	-- 不再放屏幕底部：Roblox 的物品栏就在下沿，之前的提示会被热键栏整条盖住。
	State.toastHost = mk("Frame", {
		Name = "Toasts",
		AnchorPoint = Vector2.new(UI.mobile and 0 or 0.5, UI.mobile and 1 or 0),
		Position = UI.mobile and UDim2.new(0, 8, 1, -102) or UDim2.new(0.5, 0, 0, 64),
		Size = UDim2.new(0, UI.mobile and toastWidth() or 360, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		Visible = false,
		ZIndex = 40,
	}, root)
	mk("UIListLayout", {
		Padding = UDim.new(0, 8),
		FillDirection = Enum.FillDirection.Vertical,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		VerticalAlignment = Enum.VerticalAlignment.Top,
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, State.toastHost)

	-- 桌面改键：全屏暗幕 + 只改这一张卡
	State.promptHost = mk("TextButton", {
		Name = "Prompt",
		Size = UDim2.new(1, 0, 1, 0),
		BackgroundColor3 = Color3.new(0, 0, 0),
		BackgroundTransparency = 0.62,
		BorderSizePixel = 0,
		Text = "",
		AutoButtonColor = false,
		Visible = false,
		ZIndex = 60,
	}, root)
	State.promptFrame = State.promptHost
	State.promptHost.Activated:Connect(function()
		if State.promptCancel then State.promptCancel() end
	end)

	State.promptW = UI.mobile and 300 or 320
	State.promptH = 180
	State.promptCard = mk("TextButton", {
		Name = "PromptCard",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.new(0.5, 0, 0.5, 0),
		Size = UDim2.new(0, State.promptW, 0, State.promptH),
		BackgroundColor3 = Color3.fromRGB(15, 17, 22),
		BackgroundTransparency = 0.02,
		BorderSizePixel = 0,
		AutoButtonColor = false,
		Text = "",
		ZIndex = 61,
	}, State.promptHost)
		-- State.promptCard 已在上方创建
	corner(State.promptCard, 16)
	stroke(State.promptCard, PAL.line, 0.84, 1)
	grad(State.promptCard, ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(19, 21, 27)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(11, 13, 17)),
	}), 90)
	State.promptCardScale = mk("UIScale", { Scale = 1 }, State.promptCard)

	mk("TextLabel", {
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 20, 0, 13),
		Size = UDim2.new(0, State.promptW - 40, 0, 10),
		Font = Enum.Font.Code,
		TextSize = 7,
		TextColor3 = PAL.accent,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = spread("REBIND ACTION"),
		ZIndex = 62,
	}, State.promptCard)

	State.promptTitle = mk("TextLabel", {
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 20, 0, 27),
		Size = UDim2.new(0, State.promptW - 40, 0, 24),
		Font = Enum.Font.GothamBlack,
		TextSize = 20,
		TextColor3 = PAL.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "改键",
		TextTruncate = Enum.TextTruncate.AtEnd,
		ZIndex = 62,
	}, State.promptCard)

	State.promptSub = mk("TextLabel", {
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 20, 0, 55),
		Size = UDim2.new(0, State.promptW - 40, 0, 14),
		Font = Enum.Font.Gotham,
		TextSize = 9,
		TextColor3 = PAL.faint,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "",
		TextTruncate = Enum.TextTruncate.AtEnd,
		ZIndex = 62,
	}, State.promptCard)

	State.promptKeyCap = mk("Frame", {
		Name = "KeyCap",
		AnchorPoint = Vector2.new(0.5, 0),
		Position = UDim2.new(0.5, 0, 0, 82),
		Size = UDim2.new(0, 72, 0, 52),
		BackgroundColor3 = PAL.row,
		BorderSizePixel = 0,
		ZIndex = 62,
	}, State.promptCard)

	corner(State.promptKeyCap, 10)
	State.promptKeyStroke = stroke(State.promptKeyCap, PAL.line, 0.9, 1)
	State.promptScale = mk("UIScale", { Scale = 1 }, State.promptKeyCap)
	State.promptKeyLabel = mk("TextLabel", {
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 3, 0, 0),
		Size = UDim2.new(1, -6, 1, 0),
		Font = Enum.Font.GothamBlack,
		TextSize = 20,
		TextColor3 = PAL.faint,
		Text = "…",
		TextTruncate = Enum.TextTruncate.AtEnd,
		ZIndex = 63,
	}, State.promptKeyCap)

	State.promptLine = mk("Frame", {
		BackgroundColor3 = PAL.accent,
		BackgroundTransparency = 0.85,
		BorderSizePixel = 0,
		Position = UDim2.new(0, 20, 0, 146),
		Size = UDim2.new(0, State.promptW - 40, 0, 1),
		ZIndex = 62,
	}, State.promptCard)
	grad(State.promptLine, ColorSequence.new(PAL.accent), 0, NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(0.5, 0.45),
		NumberSequenceKeypoint.new(1, 1),
	}))

	State.promptCancelBtn = mk("TextButton", {
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 20, 0, 152),
		Size = UDim2.new(0, 100, 0, 18),
		AutoButtonColor = false,
		Font = Enum.Font.Gotham,
		TextSize = 9,
		TextColor3 = PAL.faint,
		TextXAlignment = Enum.TextXAlignment.Left,
		Text = "取消 · Esc",
		ZIndex = 62,
	}, State.promptCard)
	State.promptCancelBtn.Activated:Connect(function()
		if State.promptCancel then State.promptCancel() end
	end)

	State.buildLogMenu(dock)

	placeDock()
	refreshUi()

	logv("[WrenchPro] 界面已构建（v" .. VERSION .. "，" .. tostring(computeScale()) .. "×，"
		.. (UI.mobile and "触摸" or "桌面") .. "）")
	return gui
end

-- ------------------------- 折叠 / 展开 -------------------------

function collapseDock()
	local d = State.dock
	if not d or not d.Visible then return end
	State.collapseToken = (State.collapseToken or 0) + 1
	local token = State.collapseToken
	local p = d.Position
	tw(d, {
		Position = UDim2.new(p.X.Scale, p.X.Offset - 14, p.Y.Scale, p.Y.Offset),
		BackgroundTransparency = 0.4,
	}, EASE_IN)
	task.delay(0.17, function()
		if State.collapseToken ~= token then return end
		d.Visible = false
		local m = State.mini
		if m then
			m.Visible = true
			if State.miniScale then
				State.miniScale.Scale = math.max(0.8, computeScale() * 0.85)
				tw(State.miniScale, { Scale = math.max(0.82, computeScale() * 0.96) }, EASE_BACK)
			end
		end
		refreshUi()
	end)
end

function expandDock()
	State.collapseToken = (State.collapseToken or 0) + 1
	if State.mini then State.mini.Visible = false end
	if State.dock then
		State.dock.Visible = true
		placeDock()
		playIntro()
	end
	refreshUi()
end
-- ------------------------- 扳手绑定 -------------------------

-- 只认原版扳手。其它建造工具（螺丝刀 / 抹子 / 缩放工具等）也可能带一个叫 RF 的
-- RemoteFunction，v1.54 以前的 findTool 会把它们当成扳手，绑定后还会禁用它自己的
-- LocalScript，表现就是“换到别的工具，WrenchPro 面板还在，原版工具界面没了”。
State.isBindTool = function(tool)
	if not (tool and tool:IsA("Tool")) then return false end
	local name = string.lower((string.gsub(tostring(tool.Name), "%s+", "")))
	return name == "bindtool"
end

-- v1.54 误绑留下的副作用：非 BindTool 的 RF 工具 LocalScript 被我们关过。
-- 只在新实例覆盖旧实例时做一次，且只碰“非 BindTool + 带 RF”的工具。
State.repairOtherToolScripts = function()
	local containers = { LP.Character, LP:FindFirstChild("Backpack") }
	for _, container in ipairs(containers) do
		if container then
			for _, child in ipairs(container:GetChildren()) do
				if child:IsA("Tool") and not State.isBindTool(child) and child:FindFirstChild("RF") then
					for _, d in ipairs(child:GetDescendants()) do
						if d:IsA("LocalScript") and d.Disabled then
							d.Disabled = false
							logv("[WrenchPro] 已恢复被误禁用的工具脚本：" .. child.Name .. " / " .. d.Name)
						end
					end
				end
			end
		end
	end
end

local function findTool()
	local char = LP.Character
	local function pick(container)
		if not container then return nil end
		for _, child in ipairs(container:GetChildren()) do
			if child:IsA("Tool") and State.isBindTool(child) and child:FindFirstChild("RF") then
				return child
			end
		end
		return nil
	end
	local t = pick(char)
	if t then return t end
	return pick(LP:FindFirstChild("Backpack"))
end

local function disableOriginal(tool)
	-- 只禁 BindTool 自己的原版 LocalScript；绝不碰螺丝刀 / 抹子等其它工具。
	if not State.isBindTool(tool) then return end
	State.disabledScripts = State.disabledScripts or {}
	for _, d in ipairs(tool:GetDescendants()) do
		if d:IsA("LocalScript") and not d.Disabled then
			d.Disabled = true
			table.insert(State.disabledScripts, d)
			logv("[WrenchPro] 已禁用原版脚本：" .. tostring(d.Name))
		end
	end
end

local function onEquip()
	local tool = State.tool
	if not tool or not tool.Parent then return end
	-- 装备时 Character.ChildAdded 和 Tool.Equipped 可能先后各来一次：
	-- 0.25 秒内的第二次只当作同一次装备，不重复播开场面 / 叠两条“已就绪”
	local now = os.clock()
	if State.equipped and now - (State.equipAt or -1e9) < 0.25 then return end
	State.equipAt = now
	State.equipped = true
	State.unequipping = false
	-- 如果一次提交还在跑，不要无条件把 busy 清掉：卸下再装备会打开第二个提交窗口。
	if State.submitRunning then
		State.busy = State.submitKind or "connect"
	else
		State.busy = nil
	end
	State.exitToken = (State.exitToken or 0) + 1
	if State.uiFadeTween then
		pcall(function() State.uiFadeTween:Cancel() end)
		State.uiFadeTween = nil
	end
	if State.uiFade then State.uiFade.GroupTransparency = 0 end
	-- 快速卸下再装备时，上一轮的 Toast 可能还在；先清掉，避免和新提示叠在一起。
	if State.toasts then
		for _, t in ipairs(State.toasts) do
			pcall(function() t:Destroy() end)
		end
		State.toasts = {}
	end
	if State.toastHost then State.toastHost.Visible = false end
	State.collapseToken = (State.collapseToken or 0) + 1
	if State.gui then State.gui.Enabled = true end
	if State.dock then
		State.dock.Visible = true
		placeDock()
	end
	if State.mini then State.mini.Visible = false end
	refreshBeams()
	refreshHints()
	refreshFacing()
	refreshScan()
	refreshUi()
	playIntro()
	if selectedCount() > 0 then
		toast("已就绪：框选方块 → 点连接", 2, "accent")
	else
		toast("已就绪：拖动框选要连的方块", 2, "accent")
	end
end

local function onUnequip()
	State.equipped = false
	State.unequipping = true
	State.busy = "unequip"
	State.busyToken = (State.busyToken or 0) + 1
	State.exitToken = (State.exitToken or 0) + 1
	local exitToken = State.exitToken
	local gui = State.gui
	State.prompting = false
	-- 卸下时把还挂着的按键捕获解掉，不然它会一直监听下一次按键
	if State.promptCancel then
		local c = State.promptCancel
		State.promptCancel = nil
		pcall(c)
	end
	State.promptToken = (State.promptToken or 0) + 1
	State.manualLock = nil
	if State.press then State.press = nil end
	-- 双指框选的中间状态也一并清掉，免得下次装备时卡在“正在框选”
	State.pinching = false
	State.touches = {}
	State.touchOrder = {}
	-- 卸下时别把改键面板留成“下次一装备就弹出来”
	closeKeyInput()
	if State.promptFrame then State.promptFrame.Visible = false end
	if State.boxFrame then State.boxFrame.Visible = false end
	clearSelection()
	unlockCamera()
	if State.hoverSB then State.hoverSB.Adornee = nil end
	setBeamsVisible(false)
	refreshHints()
	refreshFacing()

	-- 退场：整层 CanvasGroup 淡出 + 面板轻微缩小，0.2s 后再禁用。
	-- Toast 不在这里立刻销毁，让它跟面板一起淡掉；0.2s 后统一清。
	if State.uiFade then
		if State.uiFadeTween then
			pcall(function() State.uiFadeTween:Cancel() end)
			State.uiFadeTween = nil
		end
		State.uiFadeTween = TweenService:Create(State.uiFade,
			TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
			{ GroupTransparency = 1 })
		State.uiFadeTween:Play()
	end
	if State.uiScale then
		tw(State.uiScale, {
			Scale = math.max(0.93, State.uiScale.Scale - 0.05),
		}, TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.In))
	end
	task.delay(0.2, function()
		if State.exitToken ~= exitToken or State.equipped then return end
		if State.toasts then
			for _, t in ipairs(State.toasts) do
				pcall(function() t:Destroy() end)
			end
			State.toasts = {}
		end
		if State.toastHost then State.toastHost.Visible = false end
		if State.mini then State.mini.Visible = false end
		if gui then gui.Enabled = false end
		if State.uiFade then State.uiFade.GroupTransparency = 0 end
	end)
end

local toolConns = {}

local function dropToolConns()
	for _, c in ipairs(toolConns) do
		pcall(function() c:Disconnect() end)
	end
	toolConns = {}
end

-- 清理 / 换绑时把当初由我们禁用的原版脚本恢复，避免离开脚本后 BindTool 的原版界面
-- 或其它工具脚本永远停在 Disabled。
State.restoreOriginalScripts = function()
	for _, d in ipairs(State.disabledScripts or {}) do
		if d and d.Parent then
			pcall(function() d.Disabled = false end)
		end
	end
	State.disabledScripts = {}
end

local function bindTool(tool)
	if not tool then
		toast("没找到扳手（BindTool）：先放进背包", 3, "warn")
		return false
	end
	-- 防呆：就算调用方传错工具，也不接管、更不禁用它的脚本。
	if not State.isBindTool(tool) then return false end
	if State.tool ~= tool then
		dropToolConns()
		State.tool = tool
		disableOriginal(tool)
		table.insert(toolConns, tool.Equipped:Connect(function()
			if _G.__WrenchProCleanup ~= cleanup then return end
			onEquip()
		end))
		table.insert(toolConns, tool.Unequipped:Connect(function()
			if _G.__WrenchProCleanup ~= cleanup then return end
			onUnequip()
		end))
	end
	if tool.Parent == LP.Character then
		onEquip()
	else
		State.equipped = false
		-- 从手上取消 / 被移回背包时，Unequipped 已经触发过 onUnequip；
		-- 这里再 gui.Enabled = false 会把刚开始的 0.2s 退场直接掐断。
		if State.unequipping then
			-- 退场进行中，交给 onUnequip 的计时器收尾
		elseif State.gui and State.gui.Enabled then
			onUnequip()
		else
			if State.gui then State.gui.Enabled = false end
			if State.mini then State.mini.Visible = false end
		end
	end
	return true
end

local function rebindTool()
	if _G.__WrenchProCleanup ~= cleanup then return end
	local tool = findTool()
	if tool then
		bindTool(tool)
	else
		dropToolConns()
		State.tool = nil
		if State.restoreOriginalScripts then pcall(State.restoreOriginalScripts) end
		toast("背包里没有扳手，装备后自动接管", 2.5, "warn")
	end
end

-- ------------------------- 清理 -------------------------

function cleanup()
	State.equipped = false
	if State.restoreOriginalScripts then pcall(State.restoreOriginalScripts) end
	pcall(refreshHints)
	if State.clearWheelTags then pcall(State.clearWheelTags) end
	local tagFolder = State.wheelTagFolder
	if not (tagFolder and tagFolder.Parent) then
		tagFolder = workspace:FindFirstChild("WrenchProWheelTags")
	end
	if tagFolder and tagFolder.Parent and #tagFolder:GetChildren() == 0 then
		pcall(function() tagFolder:Destroy() end)
	end
	State.wheelTagFolder = nil
	State.touchOrder = {}
	State.touches = {}
	State.pinching = false
	dropToolConns()
	if State.heartbeatConn then
		pcall(function() State.heartbeatConn:Disconnect() end)
		State.heartbeatConn = nil
	end
	if State.promptConn then
		pcall(function() State.promptConn:Disconnect() end)
		State.promptConn = nil
	end
	if State.viewportConn then
		pcall(function() State.viewportConn:Disconnect() end)
		State.viewportConn = nil
	end
	State.promptToken = (State.promptToken or 0) + 1
	State.prompting = false
	State.manualLock = nil
	if State.gui then pcall(function() State.gui:Destroy() end) end
	if State.boxGui then pcall(function() State.boxGui:Destroy() end) end
	State.gui = nil
	State.boxGui = nil
	State.root = nil
	State.dock = nil
	State.mini = nil
	State.toastHost = nil
	State.toasts = {}
	State.boxFrame = nil
	State.boxBrackets = {}
	State.boxCount = nil
	State.boxCountText = nil
	State.boxDims = nil
	State.boxDimsText = nil
	clearSelection()
	if State.hoverSB then pcall(function() State.hoverSB:Destroy() end) end
	unlockCamera()
	for _, c in ipairs(State.conns or {}) do
		pcall(function() c:Disconnect() end)
	end
	State.conns = {}
	State.tool = nil
	State.gui = nil
	State.boxGui = nil
	State.hoverSB = nil
	if _G.__WrenchProCleanup == cleanup then _G.__WrenchProCleanup = nil end
end

_G.__WrenchProCleanup = cleanup

-- ------------------------- 启动 -------------------------

State.conns = {}

local okBuild, buildErr = pcall(buildGui)
if not okBuild then
	warn("[WrenchPro] 界面构建失败：" .. tostring(buildErr))
end

-- 悬停描边
local hoverSB = Instance.new("SelectionBox")
hoverSB.Name = "WrenchProHover"
hoverSB.Color3 = PAL.accent2
hoverSB.SurfaceColor3 = PAL.accent2
hoverSB.SurfaceTransparency = 1
hoverSB.LineThickness = 0.035
hoverSB.Parent = workspace
State.hoverSB = hoverSB

local function connect(...)
	local conns = table.pack(...)
	for _, c in ipairs(conns) do
		if c then table.insert(State.conns, c) end
	end
end

-- 盯着角色：装备扳手（工具被塞进 Character）就立刻接管，避免手上是 A 把、我们还在管背包里的 B 把
local function watchChar(char)
	if not char then return end
	connect(char.ChildAdded:Connect(function(child)
		if _G.__WrenchProCleanup ~= cleanup then return end
		-- 只接 BindTool：螺丝刀 / 抹子 / 缩放工具也可能有 RF，不能再误绑。
		if child:IsA("Tool") and State.isBindTool(child) and child:FindFirstChild("RF") then
			bindTool(child)
		end
	end))
end

connect(UIS.InputBegan:Connect(onInputBegan))
connect(UIS.InputChanged:Connect(onInputChanged))
connect(UIS.InputEnded:Connect(onInputEnded))

-- 视口变化：重算缩放并重新摆放
local function onViewport()
	if not State.dock then return end
	if State.uiScale then State.uiScale.Scale = computeScale() end
	placeDock()
	if State.mini then
		State.mini.AnchorPoint = State.dock.AnchorPoint
		State.mini.Position = State.dock.Position
	end
end

State.hookViewport = function()
	if State.viewportConn then
		pcall(function() State.viewportConn:Disconnect() end)
		State.viewportConn = nil
	end
	local c = curCam()
	if c then
		State.viewportConn = c:GetPropertyChangedSignal("ViewportSize"):Connect(onViewport)
	end
end
State.hookViewport()
connect(workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
	State.hookViewport()
	onViewport()
end))

-- 重生：等背包恢复扳手之后重新绑定
connect(LP.CharacterAdded:Connect(function()
	if _G.__WrenchProCleanup ~= cleanup then return end
	task.spawn(function()
		for _ = 1, 20 do
			task.wait(0.25)
			local bp = LP:FindFirstChild("Backpack")
			if bp and bp:FindFirstChildWhichIsA("Tool") and findTool() then
				break
			end
		end
		if _G.__WrenchProCleanup ~= cleanup then return end
		rebindTool()
		watchChar(LP.Character)
	end)
end))

-- 如果执行时扳手正装备着，先卸下再绑定，避免原版脚本残留的选层和本版打架
if _G.__WrenchProHadOld then
	State.repairOtherToolScripts()
	_G.__WrenchProHadOld = nil
end
local toolNow = findTool()
if toolNow and toolNow.Parent == LP.Character then
	local hum = LP.Character and LP.Character:FindFirstChildOfClass("Humanoid")
	if hum then
		pcall(function() hum:UnequipTools() end)
		task.wait(0.25)
	end
end

-- v1.64：开一场就重置上一场的键位 / 动作组，不再沿用上次设置。
State.resetSavedKeys()
clearSelection()
refreshScan()

local bound = bindTool(findTool())
if not bound then
	-- 等玩家把扳手放进背包 / 装备
	task.spawn(function()
		for _ = 1, 60 do
			task.wait(0.5)
			if _G.__WrenchProCleanup ~= cleanup then return end
			local t = findTool()
			if t then
				bindTool(t)
				return
			end
		end
	end)
end

watchChar(LP.Character)

refreshScan()
logv("[WrenchPro] v" .. VERSION .. " 已就绪：装备扳手 → 拖动框选 → 点「连接」。")

end

Registry.register({
    id = "wrench",
    alias = "扳手",
    name = "扳手 Pro",
    desc = "框选批量连线：所有选中方块一次提交（整合 WrenchPro v1.59）",

    state = {
        on = false,     -- 开关打开时，注入后自动就绪
        injected = 0,   -- 本次会话注入次数
    },

    -- 实际执行体；单独提出来便于测试替换
    runner = WrenchProMain,

    init = function(c, mod)
        local st = mod.state
        local refs = mod.__refs or {}
        mod.__refs = refs

        local saved = Store:get("wrench.on")
        if saved ~= nil then
            st.on = (saved == true)
        else
            st.on = (st.on == true)
        end
        st.injected = tonumber(st.injected) or 0

        local running = false

        local function refresh(text)
            if text and refs.state then
                refs.state.Text = "状态：" .. tostring(text)
            end
            if refs.count then
                refs.count.Text = string.format("本次已注入 %d 次", st.injected or 0)
            end
        end

        local function stopWrench()
            local cleanup = rawget(_G, "__WrenchProCleanup")
            if type(cleanup) == "function" then
                pcall(cleanup)
            end
            running = false
            refresh("未注入")
            return true
        end

        local function launchWrench()
            if running then
                refresh("已注入（装备背包里的扳手即可使用）")
                return true, "扳手 Pro 已经在运行"
            end
            -- 先清掉上一个实例，避免重复执行留下两套界面
            local prev = rawget(_G, "__WrenchProCleanup")
            if type(prev) == "function" then
                pcall(prev)
            end
            -- 源码里有 task.wait，必须放在能挂起的线程里跑；
            -- 线程里头再套一层 pcall，注入过程中的报错才不会静默丢掉。
            running = true
            st.injected = (st.injected or 0) + 1
            refresh("已注入（装备背包里的扳手即可使用）")
            local ok, err = pcall(function()
                task.spawn(function()
                    local good, e = pcall(mod.runner)
                    if not good then
                        running = false
                        Log.error("扳手 Pro 注入失败：" .. tostring(e))
                        safe(function()
                            refresh("注入失败")
                        end)
                        Notify.push("扳手 Pro 注入失败：" .. tostring(e), "error")
                    end
                end)
            end)
            if not ok then
                running = false
                Log.error("扳手 Pro 注入失败：" .. tostring(err))
                refresh("注入失败")
                return false, "扳手 Pro 注入失败：" .. tostring(err)
            end
            return true, "扳手 Pro 已就绪：装备背包里的扳手，拖动框选后点「连接」"
        end

        mod.api = {
            launch = launchWrench,
            stop = stopWrench,
            isRunning = function()
                return running
            end,
            refresh = refresh,
        }
    end,

    enable = function(c, mod)
        if mod.state.on and mod.api then
            task.spawn(function()
                task.wait(1.2)
                if mod.state.on and mod.api and not mod.api.isRunning() then
                    local ok, msg = mod.api.launch()
                    if not ok then
                        Notify.push(msg, "warning")
                    end
                end
            end)
        end
    end,

    disable = function(c, mod)
        if mod.api then
            mod.api.stop()
        end
    end,

    build = function(section, ui, mod)
        local st = mod.state
        local refs = mod.__refs or {}
        mod.__refs = refs

        refs.state = ui:Label(section, mod.api and mod.api.isRunning()
            and "状态：已注入（装备背包里的扳手即可使用）" or "状态：未注入")
        refs.count = ui:Label(section, string.format("本次已注入 %d 次", st.injected or 0))

        ui:Toggle(section, "启用扳手 Pro（记住开关，注入后自动就绪）", st.on, function(on)
            st.on = on
            Store:set("wrench.on", on)
            Store:set("m.wrench", mod.state)
            if not mod.api then
                return
            end
            if on then
                local ok, msg = mod.api.launch()
                Notify.push(msg, ok and "success" or "warning")
            else
                mod.api.stop()
                Notify.push("扳手 Pro 已卸载（重新开启或重进游戏可恢复原版扳手）", "info")
            end
        end)

        ui:Button(section, "重新注入扳手 Pro", function()
            if not mod.api then
                return
            end
            local ok, msg = mod.api.launch()
            Notify.push(msg, ok and "success" or "warning")
        end)

        ui:Button(section, "卸载扳手 Pro", function()
            if not mod.api then
                return
            end
            mod.api.stop()
            Notify.push("扳手 Pro 已卸载", "info")
        end)

        ui:Label(section, "用法：背包里卸下扳手 → 打开本开关 → 重新装备扳手 → 拖动框选 → 点「连接」。")
        ui:Label(section, "它接管的是名字为 BindTool 的扳手：螺丝刀、抹子等其它带远程函数的工具不会被误绑。")
        ui:Label(section, "服务端规则照旧：只能连自己名下、建造区内、开了 MakeBinds 的普通方块。关闭本开关会一并清理它建的界面。")
    end,
})

--===============================================================================================
-- 10.10 模块：商店（原 miscellaneous 的松树买家）
--===============================================================================================
Registry.register({
    id = "shop",
    alias = "商店",
    name = "商店",
    desc = "批量购买物品",

    state = {
        qty = 1,
        item = "PineTree",
    },

    init = function(c, mod)
        local st = mod.state

        local function remote(name)
            local r
            safe(function()
                r = workspace:FindFirstChild(name)
            end)
            if r and (r:IsA("RemoteFunction") or r:IsA("RemoteEvent")) then
                return r
            end
            return nil
        end

        mod.api = {
            items = function()
                return { "PineTree" }
            end,
            buy = function(item, qty)
                item = item or st.item
                qty = math.max(1, math.floor(tonumber(qty) or 1))
                local rf = remote("ItemBoughtFromShop")
                if not rf then
                    return false, "找不到 ItemBoughtFromShop，本场景没有这个商店"
                end
                local ok = pcall(function()
                    rf:InvokeServer(item, qty)
                end)
                if not ok then
                    return false, "服务器拒绝了这次购买"
                end
                return true, string.format("已请求购买 %s × %d", tostring(item), qty)
            end,
        }
    end,

    enable = function() end,
    disable = function() end,

    build = function(section, ui, mod)
        local st = mod.state

        ui:Input(section, "购买数量", "输入数量后按回车", tostring(st.qty), function(text)
            local n = tonumber((tostring(text):gsub("[^%d]", "")))
            if not n or n < 1 then
                Notify.push("请输入不小于 1 的整数", "warning")
                return
            end
            st.qty = math.floor(n)
            Store:set("shop.qty", st.qty)
            Notify.push("数量已设为 " .. tostring(st.qty), "info")
        end)

        ui:Button(section, "购买松树（PineTree）", function()
            if not mod.api then
                return
            end
            local ok, msg = mod.api.buy("PineTree", st.qty)
            Notify.push(msg, ok and "success" or "warning")
        end)

        ui:Label(section, "购买走 ItemBoughtFromShop 远程函数，金币由服务器结算，不会凭空产生。")
    end,
})

--===============================================================================================
-- 10.11 模块：杂项（点击距离、传送门、背包）
--===============================================================================================
Registry.register({
    id = "misc",
    alias = "杂项",
    name = "杂项",
    desc = "点击距离、传送门配对、背包查看",

    state = {
        portal = false,
        unlocked = 0,
    },

    init = function(c, mod)
        local st = mod.state
        local links = {}
        local portals = setmetatable({}, { __mode = "k" })
        local readyAt = 0

        -- ① 点击距离 ------------------------------------------------------------------------
        local function unlockClickDistance()
            local n = 0
            local ok, list = pcall(function()
                return workspace:GetDescendants()
            end)
            if not ok or not list then
                return 0
            end
            for i = 1, #list do
                local d = list[i]
                if d:IsA("ClickDetector") then
                    if pcall(function()
                        d.MaxActivationDistance = 1 / 0
                    end) then
                        n = n + 1
                    end
                end
            end
            st.unlocked = n
            return n
        end

        -- ② 传送门配对 ----------------------------------------------------------------------
        local function portalPart(model)
            local p
            safe(function()
                p = model:FindFirstChild("PortalPart") or model:FindFirstChild("PPart")
            end)
            if p and p:IsA("BasePart") then
                return p
            end
            return nil
        end

        local function colorOf(model)
            local p = portalPart(model)
            return p and p.Color or nil
        end

        local function sameColor(a, b)
            if not a or not b then
                return false
            end
            local eps = 0.05
            return math.abs(a.R - b.R) <= eps
                and math.abs(a.G - b.G) <= eps
                and math.abs(a.B - b.B) <= eps
        end

        local function allPortals()
            local out = {}
            local blocks
            safe(function()
                blocks = workspace:FindFirstChild("Blocks")
            end)
            if not blocks then
                return out
            end
            local ok, list = pcall(function()
                return blocks:GetDescendants()
            end)
            if not ok or not list then
                return out
            end
            for i = 1, #list do
                local d = list[i]
                if d:IsA("Model") and d.Name == "Portal" then
                    out[#out + 1] = d
                end
            end
            return out
        end

        local function warpThrough(model)
            if not st.portal or os.clock() < readyAt then
                return
            end
            local mine = colorOf(model)
            if not mine then
                return
            end
            local target
            local list = allPortals()
            for i = 1, #list do
                if list[i] ~= model and sameColor(mine, colorOf(list[i])) then
                    target = list[i]
                    break
                end
            end
            if not target then
                return
            end
            local part = portalPart(target)
            local hrp = Util.getHRP()
            if not part or not hrp then
                return
            end
            readyAt = os.clock() + 1
            pcall(function()
                hrp.CFrame = part.CFrame + Vector3.new(0, 3, 0)
            end)
        end

        local function hookPortal(model)
            if portals[model] then
                return
            end
            local part = portalPart(model)
            if not part then
                return
            end
            portals[model] = true
            links[#links + 1] = track(part.Touched:Connect(function(hit)
                local char = LocalPlayer.Character
                if st.portal and char and hit and hit:IsDescendantOf(char) then
                    warpThrough(model)
                end
            end))
        end

        local function scanPortals()
            local list = allPortals()
            for i = 1, #list do
                hookPortal(list[i])
            end
            local blocks
            safe(function()
                blocks = workspace:FindFirstChild("Blocks")
            end)
            if blocks then
                links[#links + 1] = track(blocks.DescendantAdded:Connect(function(d)
                    if st.portal and d:IsA("Model") and d.Name == "Portal" then
                        hookPortal(d)
                    end
                end))
            end
            return #list
        end

        local function stopPortal()
            st.portal = false
            for i = #links, 1, -1 do
                pcall(function()
                    links[i]:Disconnect()
                end)
                links[i] = nil
            end
            portals = setmetatable({}, { __mode = "k" })
        end

        mod.api = {
            unlockClickDistance = unlockClickDistance,

            startPortal = function()
                if st.portal then
                    return true, 0
                end
                st.portal = true
                local n = scanPortals()
                return true, n
            end,

            stopPortal = stopPortal,

            backpack = function()
                local out = {}
                safe(function()
                    local bp = LocalPlayer:FindFirstChild("Backpack")
                    if bp then
                        for _, t in ipairs(bp:GetChildren()) do
                            if t:IsA("Tool") then
                                out[#out + 1] = t.Name
                            end
                        end
                    end
                    if LocalPlayer.Character then
                        for _, t in ipairs(LocalPlayer.Character:GetChildren()) do
                            if t:IsA("Tool") then
                                out[#out + 1] = t.Name .. "（手持）"
                            end
                        end
                    end
                end)
                table.sort(out)
                return out
            end,
        }
    end,

    enable = function() end,

    disable = function(c, mod)
        if mod.api then
            mod.api.stopPortal()
        end
    end,

    build = function(section, ui, mod)
        local st = mod.state

        ui:Button(section, "解锁全部点击距离", function()
            if not mod.api then
                return
            end
            local n = mod.api.unlockClickDistance()
            if n > 0 then
                Notify.push("已把 " .. tostring(n) .. " 个 ClickDetector 设为无限距离", "success")
            else
                Notify.push("当前场景没有 ClickDetector", "warning")
            end
        end)

        ui:Toggle(section, "传送门配对（踩到就传到同色那个）", st.portal, function(on)
            if not mod.api then
                return
            end
            if on then
                local _, n = mod.api.startPortal()
                if (n or 0) == 0 then
                    Notify.push("Blocks 里没找到传送门", "warning")
                else
                    Notify.push("已接管 " .. tostring(n) .. " 个传送门", "success")
                end
            else
                mod.api.stopPortal()
                Notify.push("已关闭传送门配对", "info")
            end
        end)

        local bpList = ui:List(section, 110)
        local function refreshBp()
            ui:ClearList(bpList)
            local items = mod.api and mod.api.backpack() or {}
            if #items == 0 then
                ui:EmptyHint(bpList, "背包是空的", "对局开始后会出现工具")
                return
            end
            for i = 1, #items do
                ui:ListButton(bpList, items[i], function() end, i)
            end
        end
        refreshBp()
        ui:Button(section, "刷新背包列表", refreshBp)
    end,
})

--===============================================================================================
-- 10.12 模块：缩小（原 free-troll 的 shortify，逐行还原）
-- 机制（参考脚本 52768/52794/53562/53797/53824）：
--   J()  → LocalPlayer.Character.HumanoidRootPart
--   F()  → workspace.Blocks/<我的名字>（开启 ShareBlocks 时取队长名）
--   D(n) → 取工具：先在背包找，找不到就把它从角色身上拿下来、
--          停掉工具内所有 LocalScript、移进背包；返回 (工具, 还原函数)
--   o(t) → 用 DeleteTool 的 RF 逐个删除刚生成的方块（原脚本用于"挤完就撤"）
--   g3(目标, 倍率)：
--        需要层数 = max(0, layersOf(倍率) - layersOf(目标.Size.Y))
--        取 Data 里第一个数量 > 0 的方块类型
--        监听 F() 的 ChildAdded 收集新方块
--        逐层 InvokeServer(方块名, 数量, 目标, CFrame.new(0, -Size.Y/2-1, 0, 1,0,0,0,0,0,0,1,0), true)
--        最后删除刚生成的方块，收工
--===============================================================================================
Registry.register({
    id = "shrink",
    alias = "缩小",
    name = "缩小",
    desc = "用方块把人挤小（自己 / 区域访客）",

    state = {
        on = false,
        scale = 0.25,
        method = "reference",   -- reference = 原脚本方块方式（默认）；scale = 备用体型缩放
        nearby = 0,             -- 近距离模式半径；0 = 只用区域判定
        anyZone = true,         -- true = 任意区域里的都处理；false = 只处理自己所在区域（原脚本严格模式）
    },

    init = function(c, mod)
        local st = mod.state
        local refs = mod.__refs or {}

        -- ------------------------------------------------------------------ J()
        local function getHRP()
            return Util.getHRP()
        end

        -- ------------------------------------------------------------------ F()
        local function myBlocksFolder()
            local blocks
            safe(function()
                blocks = workspace:FindFirstChild("Blocks")
            end)
            if not blocks then
                return nil
            end
            local name = LocalPlayer.Name
            local settings
            safe(function()
                settings = LocalPlayer:FindFirstChild("Settings")
            end)
            local share = settings and settings:FindFirstChild("ShareBlocks")
            if share and share.Value == true and LocalPlayer.Team then
                local teamFolder
                safe(function()
                    teamFolder = workspace:FindFirstChild(LocalPlayer.Team.Name) or LocalPlayer.Team
                end)
                local leader = teamFolder and teamFolder:FindFirstChild("TeamLeader")
                if leader and type(leader.Value) == "string" and leader.Value ~= "" then
                    name = leader.Value
                end
            end
            return blocks:FindFirstChild(name)
        end

        -- ------------------------------------------------------------------ D(工具名)
        -- 工具名在游戏里可能带空格（"Building Tool"），统一去掉空格和连字符再比
        local function normName(s)
            return (string.lower(tostring(s)):gsub("[%s%-_]", ""))
        end

        local function matchTool(container, toolName)
            local want = normName(toolName)
            for _, t in ipairs(container:GetChildren()) do
                if t:IsA("Tool") and normName(t.Name) == want then
                    return t
                end
            end
            return nil
        end

        -- 原脚本 D(工具名)：
        --   ① 先看角色身上（已装备）——直接用，不做任何改动
        --   ② 再看背包——停掉工具内的 LocalScript，然后【装备到角色身上】，用完再放回背包并恢复脚本
        -- 之前我把这一步做反了（把工具塞回背包），服务端因此不认这次放置请求。
        local function prepareTool(toolName)
            local bp, char
            safe(function()
                bp = LocalPlayer:FindFirstChildOfClass("Backpack")
                char = LocalPlayer.Character
            end)
            local noop = function() end

            if char then
                local equipped = matchTool(char, toolName)
                if equipped then
                    return equipped, noop
                end
            end

            if not bp then
                return nil, noop
            end
            local tool = matchTool(bp, toolName)
            if not tool then
                return nil, noop
            end

            -- 停掉工具自带的脚本，避免它和我们同时发请求
            local disabled = {}
            pcall(function()
                for _, d in ipairs(tool:GetDescendants()) do
                    if d:IsA("LocalScript") and not d.Disabled then
                        d.Disabled = true
                        disabled[#disabled + 1] = d
                    end
                end
            end)

            -- 装备到角色身上
            local equippedOk = false
            if char then
                equippedOk = pcall(function()
                    tool.Parent = char
                end)
            end

            local function cleanup()
                if equippedOk and char and tool.Parent == char and bp then
                    pcall(function()
                        tool.Parent = bp
                    end)
                end
                for _, d in ipairs(disabled) do
                    if d.Parent then
                        pcall(function()
                            d.Disabled = false
                        end)
                    end
                end
            end

            return tool, cleanup
        end

        -- ------------------------------------------------------------------ o(方块列表)
        local function deleteBlocks(list)
            if #list == 0 then
                return
            end
            local tool, cleanup = prepareTool("DeleteTool")
            local rf = tool and tool:FindFirstChild("RF")
            if not rf then
                cleanup()
                return
            end
            for i = 1, #list do
                local part = list[i]
                if part and part.Parent then
                    task.spawn(function()
                        pcall(function()
                            rf:InvokeServer(part)
                        end)
                    end)
                end
            end
            task.wait(0.1)
            cleanup()
        end

        -- ------------------------------------------------------------------ 方块类型
        local BLOCKS = {
            "WoodBlock", "SmoothWoodBlock", "PlasticBlock", "StoneBlock", "BrickBlock",
            "SandBlock", "GrassBlock", "ConcreteBlock", "BouncyBlock", "FabricBlock",
            "CoalBlock", "RustedBlock", "ToyBlock", "IceBlock", "GlassBlock",
            "MetalBlock", "MarbleBlock", "NeonBlock", "ObsidianBlock", "TitaniumBlock",
            "GoldBlock",
        }

        local function blockOf()
            local data
            safe(function()
                data = LocalPlayer:FindFirstChild("Data")
            end)
            if not data then
                return "WoodBlock", 0
            end
            for i = 1, #BLOCKS do
                local v
                safe(function()
                    v = data:FindFirstChild(BLOCKS[i])
                end)
                local n = v and tonumber(v.Value) or 0
                if n > 0 then
                    return BLOCKS[i], n
                end
            end
            return "WoodBlock", 0
        end

        local function layersOf(size)
            if size >= 1.5 then
                return 0
            end
            if size >= 1 then
                return 1
            end
            if size >= 0.3 then
                return 2
            end
            return 3
        end

        -- ------------------------------------------------------------------ 放置请求
        -- 原脚本的其它放置路径（Infinite Blocks / 队列）用的是 8 个参数：
        --   (方块名, 持有数量, 目标实例, 相对偏移CFrame, true, 世界CFrame, 备选CFrame, false)
        -- 旧版缩小只传 5 个，当前服务端可能因为缺后三个而直接丢弃，所以统一按 8 个发。
        local lastError

        local function invokePlace(rf, name, count, target, offset)
            if rf:IsA("RemoteFunction") then
                return pcall(function()
                    return rf:InvokeServer(name, count, target, offset, true, nil, nil, false)
                end)
            end
            return pcall(function()
                rf:FireServer(name, count, target, offset, true, nil, nil, false)
                return true
            end)
        end

        -- ------------------------------------------------------------------ 条件检查
        local function inspect()
            local lines = {}
            local bp = LocalPlayer:FindFirstChildOfClass("Backpack")
            local tool, where
            if bp then
                tool = matchTool(bp, "BuildingTool")
                where = "背包"
            end
            if not tool and LocalPlayer.Character then
                tool = matchTool(LocalPlayer.Character, "BuildingTool")
                where = "手上"
            end
            if tool then
                lines[#lines + 1] = "建筑工具：找到（" .. tool.Name .. " · " .. tostring(where) .. "）"
            else
                lines[#lines + 1] = "建筑工具：没找到"
            end

            local rf = tool and tool:FindFirstChild("RF")
            if rf then
                lines[#lines + 1] = "RF：" .. tostring(rf.ClassName)
            else
                lines[#lines + 1] = "RF：没找到"
            end

            local name, count = blockOf()
            lines[#lines + 1] = string.format("方块：%s × %s", tostring(name), tostring(count))

            local hrp = getHRP()
            if hrp then
                local s = tonumber(st.scale) or 0.25
                local need = math.max(0, layersOf(s) - layersOf(hrp.Size.Y))
                lines[#lines + 1] = string.format("需要放置：%d 层（HRP 高 %.2f，目标 ×%.2f）", need, hrp.Size.Y, s)
            else
                lines[#lines + 1] = "角色：未就绪"
            end

            local folder = myBlocksFolder()
            if folder then
                lines[#lines + 1] = "方块文件夹：Blocks/" .. tostring(folder.Name)
            else
                lines[#lines + 1] = "方块文件夹：没找到（新方块将无法自动清理）"
            end

            if lastError then
                lines[#lines + 1] = "最近一次错误：" .. tostring(lastError)
            end
            return lines
        end

        -- ------------------------------------------------------------------ g3(目标, 倍率)
        local function shortify(target, scale)
            if not target or not target.Parent then
                return false, "目标无效"
            end
            local need = math.max(0, layersOf(tonumber(scale) or 0.25) - layersOf(target.Size.Y))
            if need == 0 then
                return false, "倍率比当前尺寸还大，不需要处理"
            end

            local name, count = blockOf()
            if count <= 0 then
                return false, "Data 里没有可用的方块数量"
            end

            local tool, cleanup = prepareTool("BuildingTool")
            local rf = tool and tool:FindFirstChild("RF")
            if not rf then
                cleanup()
                return false, "背包里没有建筑工具（BuildingTool）"
            end

            -- 收集这次新生成的方块，用于事后删除
            local created = {}
            local link
            local folder = myBlocksFolder()
            if folder then
                link = folder.ChildAdded:Connect(function(child)
                    if child.Name == name then
                        created[#created + 1] = child
                    end
                end)
            end

            for i = 1, need do
                -- 相对偏移：贴到目标下方（与原来一致的 12 参数 CFrame）
                local offset = CFrame.new(0, -(target.Size.Y / 2) - 1, 0, 1, 0, 0, 0, 0, 0, 0, 1, 0)
                local ok2, res2 = invokePlace(rf, name, count, target, offset)
                if not ok2 then
                    lastError = tostring(res2)
                elseif res2 == nil then
                    lastError = "InvokeServer 返回 nil（服务器没有给出结果）"
                else
                    lastError = nil
                end
                task.wait(0.1)
            end

            cleanup()
            if link then
                task.wait(0.25)
                pcall(function()
                    link:Disconnect()
                end)
            end

            local placed = #created
            deleteBlocks(created)

            if folder and placed == 0 then
                return false, string.format(
                    "已发出 %d 次放置请求，但你的方块文件夹里没有新增方块%s",
                    need, lastError and ("（错误：" .. lastError .. "）") or "")
            end
            return true, string.format("已放置 %d 层方块（随后清理）", need)
        end

        -- ------------------------------------------------------------------ 备用：体型缩放
        local scaled = setmetatable({}, { __mode = "k" })

        local function applyScale(char, s)
            if not char then
                return false
            end
            local hum
            safe(function()
                hum = char:FindFirstChildOfClass("Humanoid")
            end)
            local ok = false
            if hum then
                ok = pcall(function()
                    hum.BodyHeightScale = s
                    hum.BodyWidthScale = s
                    hum.BodyDepthScale = s
                    hum.HeadScale = s
                end)
            end
            if not ok then
                ok = pcall(function()
                    char:ScaleTo(s)
                end)
            end
            return ok
        end

        local function restoreAll()
            for char in pairs(scaled) do
                applyScale(char, 1)
            end
            scaled = setmetatable({}, { __mode = "k" })
        end

        -- ------------------------------------------------------------------ 对外
        local function shrinkSelf()
            if st.method == "scale" then
                local char = LocalPlayer.Character
                if not char then
                    return false, "角色未就绪"
                end
                local s = tonumber(st.scale) or 1
                if s < 0.05 then s = 0.05 end
                if s > 2 then s = 2 end
                if applyScale(char, s) then
                    scaled[char] = true
                    return true, string.format("已把自己缩到 ×%.2f（仅本地）", s)
                end
                return false, "当前角色不支持体型缩放"
            end

            local hrp = getHRP()
            if not hrp then
                return false, "角色未就绪"
            end
            return shortify(hrp, st.scale)
        end

        local function restoreSelf()
            local char = LocalPlayer.Character
            if not char then
                return false, "角色未就绪"
            end
            if st.method ~= "scale" then
                return false, "原脚本方式不提供恢复（方块会自行清理）"
            end
            applyScale(char, 1)
            scaled[char] = nil
            return true, "已恢复原始体型"
        end

        -- ---------------------------------------------------------------- 目标判定
        -- 照原脚本 B(区域) 的做法：区域可能是 BasePart，也可能是 Model。
        --   BasePart → 直接用 CFrame / Size
        --   Model    → GetBoundingBox() 拿到 (CFrame, Size)
        -- 之前只认 BasePart，区域是 Model 时会被整段跳过，于是"只能缩自己"。
        local ZONE_MARGIN = 4
        local ZONE_TTL = 3
        local zoneList, zoneStamp = {}, -1e9

        local function zoneBox(obj)
            if not obj then
                return nil
            end
            if obj:IsA("BasePart") then
                return obj.CFrame, obj.Size
            end
            if obj:IsA("Model") then
                local ok, cf, size = pcall(function()
                    return obj:GetBoundingBox()
                end)
                if ok and cf and size then
                    return cf, size
                end
            end
            return nil
        end

        local function rebuildZones()
            zoneList = {}
            local ok, list = pcall(function()
                return workspace:GetDescendants()
            end)
            if not ok or not list then
                return
            end
            for i = 1, #list do
                local d = list[i]
                local low = string.lower(d.Name)
                if string.find(low, "zone", 1, true) and (d:IsA("BasePart") or d:IsA("Model")) then
                    zoneList[#zoneList + 1] = d
                end
            end
        end

        local function zonesNow()
            local now = os.clock()
            if now - zoneStamp >= ZONE_TTL then
                zoneStamp = now
                rebuildZones()
            end
            return zoneList
        end

        -- 原脚本只比 X / Z（Y 不限），所以站在区域正上方也算在里面
        local function insideBox(cf, size, pos)
            local ok, lp = pcall(function()
                return cf:PointToObjectSpace(pos)
            end)
            if not ok or not lp then
                return false
            end
            local half = size * 0.5
            return math.abs(lp.X) <= half.X + ZONE_MARGIN
                and math.abs(lp.Z) <= half.Z + ZONE_MARGIN
        end

        -- 我在哪个区域里（原脚本先做这一步，不在区域里就不处理任何人）
        local function myZoneBox(mine)
            if not mine then
                return nil
            end
            local list = zonesNow()
            for i = 1, #list do
                local cf, size = zoneBox(list[i])
                if cf and size and insideBox(cf, size, mine.Position) then
                    return cf, size
                end
            end
            return nil
        end

        local function zoneTargets()
            local out, seen = {}, {}
            local mine = getHRP()
            local list = zonesNow()
            local radius = tonumber(st.nearby) or 0
            local myCF, mySize = myZoneBox(mine)

            local function inSomeZone(pos)
                for i = 1, #list do
                    local cf, size = zoneBox(list[i])
                    if cf and size and insideBox(cf, size, pos) then
                        return true
                    end
                end
                return false
            end

            local function accept(pos)
                -- 严格模式 = 原脚本行为：自己不在任何区域里，就一个人都不处理
                if not st.anyZone then
                    if not myCF then
                        return false
                    end
                    return insideBox(myCF, mySize, pos)
                end
                return inSomeZone(pos)
            end

            for _, plr in ipairs(Players:GetPlayers()) do
                if plr ~= LocalPlayer and plr.Character then
                    local hrp
                    safe(function()
                        hrp = plr.Character:FindFirstChild("HumanoidRootPart")
                    end)
                    if hrp then
                        local hit = accept(hrp.Position)
                        if not hit and radius > 0 and mine then
                            if (mine.Position - hrp.Position).Magnitude <= radius then
                                hit = true
                            end
                        end
                        if hit and not seen[plr.Character] then
                            seen[plr.Character] = true
                            out[#out + 1] = { char = plr.Character, hrp = hrp, name = plr.Name }
                        end
                    end
                end
            end
            return out
        end

        local function tick()
            local list = zoneTargets()
            local inside, done, failed = {}, 0, {}
            for i = 1, #list do
                local item = list[i]
                inside[item.char] = true
                if st.method == "scale" then
                    if applyScale(item.char, tonumber(st.scale) or 1) then
                        scaled[item.char] = true
                        done = done + 1
                    else
                        failed[#failed + 1] = item.name .. "：体型缩放失败"
                    end
                else
                    local pok, res, msg = pcall(shortify, item.hrp, st.scale)
                    if pok and res then
                        done = done + 1
                    else
                        failed[#failed + 1] = tostring(item.name) .. "：" .. tostring(pok and msg or res)
                    end
                end
            end
            if st.method == "scale" then
                for char in pairs(scaled) do
                    if char ~= LocalPlayer.Character and not inside[char] then
                        applyScale(char, 1)
                        scaled[char] = nil
                    end
                end
            end
            lastRun = { total = #list, done = done, failed = failed }
            if mod.__refreshTargets then
                pcall(mod.__refreshTargets)
            end
            return #list
        end

        local thread
        local function start()
            if st.on then
                return true
            end
            st.on = true
            thread = task.spawn(function()
                while st.on and mod.enabled and isAlive() do
                    safe(tick)
                    task.wait(2)   -- 与原脚本一致
                end
            end)
            return true
        end

        local function stop()
            st.on = false
            thread = nil
            restoreAll()
        end

        mod.api = {
            shrinkSelf = shrinkSelf,
            restoreSelf = restoreSelf,
            shortify = shortify,
            start = start,
            stop = stop,
            tick = tick,
            blockOf = blockOf,
            myBlocks = myBlocksFolder,
            inspect = inspect,
            lastRun = function()
                return lastRun
            end,
            debug = function()
                local list = zoneTargets()
                local names = {}
                for i = 1, #list do
                    names[i] = list[i].name
                end
                local parts, models = 0, 0
                local zl = zonesNow()
                for i = 1, #zl do
                    local z = zl[i]
                    if z and z:IsA("Model") then
                        models = models + 1
                    elseif z then
                        parts = parts + 1
                    end
                end
                local mine = getHRP()
                local myCF = myZoneBox(mine)
                return {
                    zones = #zl,
                    parts = parts,
                    models = models,
                    inZone = myCF ~= nil,
                    targets = #list,
                    names = names,
                }
            end,
            method = function()
                return st.method == "reference" and "原脚本方块方式" or "体型缩放（备用）"
            end,
            setMethod = function(m)
                st.method = (m == "scale") and "scale" or "reference"
                restoreAll()
                return st.method == "reference" and "原脚本方块方式" or "体型缩放（备用）"
            end,
            restoreAll = restoreAll,
        }
    end,

    enable = function(c, mod)
        if mod.state.on and mod.api then
            mod.api.start()
        end
    end,

    disable = function(c, mod)
        if mod.api then
            mod.api.stop()
        end
    end,

    build = function(section, ui, mod)
        local st = mod.state
        local refs = mod.__refs or {}

        local function methodText()
            return st.method == "reference"
                and "实现方式：原脚本方块方式（把方块放到目标身上再清理）"
                or "实现方式：体型缩放（备用，仅本地）"
        end

        refs.method = ui:Label(section, methodText())

        -- 条件检查：方块方式跑不通时，这里能直接看出卡在哪一步
        local diagRow = ui:List(section, 132)
        local function refreshDiag()
            ui:ClearList(diagRow)
            local lines = (mod.api and mod.api.inspect and mod.api.inspect()) or { "模块尚未初始化" }
            for i = 1, #lines do
                ui:ListButton(diagRow, lines[i], function() end, i)
            end
        end
        refreshDiag()
        mod.__refreshDiag = refreshDiag

        ui:Button(section, "检查条件（排查用）", refreshDiag)

        ui:Button(section, "切换实现方式", function()
            if not mod.api then
                return
            end
            local nxt = (st.method == "reference") and "scale" or "reference"
            local label = mod.api.setMethod(nxt)
            Store:set("shrink.method", nxt)
            if refs.method then
                refs.method.Text = methodText()
            end
            Notify.push("已切换为：" .. tostring(label), "info")
        end)

        ui:Slider(section, "缩小倍率", 0.02, 1.75, 0.01, st.scale, function(v)
            st.scale = v
            Store:set("shrink.scale", v)
        end)

        ui:Button(section, "缩小自己", function()
            if not mod.api then
                return
            end
            local ok, msg = mod.api.shrinkSelf()
            Notify.push(msg, ok and "success" or "warning")
            if mod.__refreshDiag then
                mod.__refreshDiag()
            end
        end)

        ui:Button(section, "恢复自己的体型", function()
            if not mod.api then
                return
            end
            local ok, msg = mod.api.restoreSelf()
            Notify.push(msg, ok and "info" or "warning")
        end)

        ui:Toggle(section, "持续缩小区域访客", st.on, function(on)
            if not mod.api then
                return
            end
            if on then
                mod.api.start()
                Notify.push("已开启：每 2 秒处理一次区域内玩家", "success")
            else
                mod.api.stop()
                Notify.push("已关闭", "info")
            end
        end)

        ui:Button(section, "立即处理一次", function()
            if not mod.api then
                return
            end
            local n = mod.api.tick()
            if not n or n == 0 then
                local hint = (tonumber(st.nearby) or 0) == 0
                    and "没找到区域内的其他玩家（可把「近距离半径」调大）"
                    or "半径范围内没有其他玩家"
                Notify.push(hint, "warning")
                return
            end
            local r = mod.api.lastRun and mod.api.lastRun() or nil
            if r and #r.failed > 0 then
                Notify.push(string.format("目标 %d 人，完成 %d，失败 %d：%s",
                    r.total, r.done, #r.failed, table.concat(r.failed, "；")), "warning")
            else
                Notify.push("已处理 " .. tostring(n) .. " 名玩家", "success")
            end
        end)

        ui:Slider(section, "近距离半径（0 = 只用区域判定）", 0, 200, 5, st.nearby, function(v)
            st.nearby = v
            Store:set("shrink.nearby", v)
            if refs.targets then
                refs.targets.Text = "可缩小目标：已改半径，点「检查目标」刷新"
            end
        end)

        ui:Toggle(section, "严格模式：只处理自己所在区域（原脚本行为）", not st.anyZone, function(on)
            st.anyZone = not on
            Store:set("shrink.anyZone", st.anyZone)
            if on then
                Notify.push("已开启严格模式：只有你站在区域里时才会处理该区域内的人", "info")
            else
                Notify.push("已关闭严格模式：任意区域里的人都算目标", "info")
            end
            if mod.__refreshTargets then
                pcall(mod.__refreshTargets)
            end
        end)

        refs.targets = ui:Label(section, "可缩小目标：未扫描")

        local function refreshTargets()
            if not mod.api or not mod.api.debug then
                return
            end
            local d = mod.api.debug()
            if refs.targets then
                if d.zones == 0 and (tonumber(st.nearby) or 0) == 0 then
                    refs.targets.Text = "可缩小目标：0（没找到区域对象；把上面的近距离半径调大即可）"
                else
                    refs.targets.Text = string.format(
                        "区域对象 %d 个（部件 %d / 模型 %d）· 我在区域内：%s · 可缩小目标 %d 人%s",
                        d.zones, d.parts, d.models, d.inZone and "是" or "否", d.targets,
                        d.targets > 0 and ("（" .. table.concat(d.names, "、") .. "）") or "")
                end
            end
        end
        mod.__refreshTargets = refreshTargets

        ui:Button(section, "检查目标（排查用）", refreshTargets)

        ui:Label(section, "原脚本方式：层数 = layersOf(倍率) - layersOf(目标尺寸)，0.3 以下固定 3 层；需要背包里有 BuildingTool 和 Data 里的方块。")
        ui:Label(section, "放完会把这次新生成的方块删掉（原脚本行为）；如果方块没被删干净，检查背包里是否有 DeleteTool。")
    end,
})

--===============================================================================================
-- 11. 模块：Visuals / ESP（原 UtilityWidget-visuals-esp）
--===============================================================================================
Registry.register({
    id = "visuals",
    alias = "透视",
    name = "视觉透视",
    desc = "玩家高亮、名字、屏幕追踪线",

    state = {
        master = false,      -- 原脚本的总开关：一次控制高亮 / 名字 / 追踪线
        highlight = false,
        names = false,
        tracers = false,
        chestEsp = false,
        vehicleEsp = false,
        distance = 2500,
        colorMode = "team",
    },

    init = function(c, mod)
        local st = mod.state
        local tracked = {}
        local drawingCache = {}
        local overlay

        local Drawing = rawget(_G, "Drawing")

        local function ensureOverlay()
            if overlay and overlay.Parent then
                return overlay
            end
            local pg = LocalPlayer:FindFirstChild("PlayerGui")
            if not pg then
                return nil
            end
            overlay = inst("ScreenGui", {
                Name = "OnyxESPLabels",
                ResetOnSpawn = false,
                IgnoreGuiInset = true,
                DisplayOrder = 5,
            }, pg)
            return overlay
        end

        local function colorFor(plr)
            if st.colorMode == "static" then
                return Color3.fromRGB(255, 90, 90)
            end
            if plr.Team and plr.Team.TeamColor then
                return plr.Team.TeamColor.Color
            end
            return Color3.fromRGB(255, 120, 120)
        end

        local function cleanupEntry(plr)
            local e = tracked[plr]
            if not e then
                return
            end
            -- 追踪线由 drawingCache 统一持有与释放，这里只清理实例对象，避免重复 Remove
            safe(function() if e.highlight then e.highlight:Destroy() end end)
            safe(function() if e.billboard then e.billboard:Destroy() end end)
            tracked[plr] = nil
        end

        local function cleanupAll()
            local players = {}
            for plr in pairs(tracked) do
                players[#players + 1] = plr
            end
            for i = 1, #players do
                cleanupEntry(players[i])
            end
            local lines = {}
            for plr in pairs(drawingCache) do
                lines[#lines + 1] = plr
            end
            for i = 1, #lines do
                local line = drawingCache[lines[i]]
                if line and line.Remove then
                    safe(function()
                        line:Remove()
                    end)
                end
                drawingCache[lines[i]] = nil
            end
        end

        local function ensureEntry(plr)
            local char = plr.Character
            if not char then
                return nil
            end
            local hrp = char:FindFirstChild("HumanoidRootPart")
            if not hrp then
                return nil
            end
            local e = tracked[plr]
            if not e then
                e = {}
                tracked[plr] = e
            end

            if st.highlight then
                if not e.highlight or e.highlight.Parent ~= char then
                    safe(function()
                        if e.highlight then
                            e.highlight:Destroy()
                        end
                        e.highlight = inst("Highlight", {
                            Name = "OnyxESP",
                            FillTransparency = 0.65,
                            OutlineTransparency = 0.1,
                            FillColor = colorFor(plr),
                            OutlineColor = colorFor(plr),
                        }, char)
                    end)
                end
            elseif e.highlight then
                e.highlight:Destroy()
                e.highlight = nil
            end

            if st.names then
                if not e.billboard or e.billboard.Parent ~= char then
                    safe(function()
                        if e.billboard then
                            e.billboard:Destroy()
                        end
                        local bb = inst("BillboardGui", {
                            Name = "OnyxName",
                            Size = UDim2.new(0, 120, 0, 26),
                            StudsOffset = Vector3.new(0, 2.6, 0),
                            AlwaysOnTop = true,
                        }, char)
                        inst("TextLabel", {
                            Size = UDim2.new(1, 0, 1, 0),
                            BackgroundTransparency = 1,
                            Font = Enum.Font.GothamBold,
                            TextSize = 12,
                            TextColor3 = colorFor(plr),
                            TextStrokeTransparency = 0.4,
                            Text = plr.Name,
                        }, bb)
                        e.billboard = bb
                    end)
                end
            elseif e.billboard then
                e.billboard:Destroy()
                e.billboard = nil
            end

            return e, hrp
        end

        local function updateTracer(plr, hrp, e)
            if not Drawing then
                return
            end
            local cam = workspace.CurrentCamera
            if not cam then
                return
            end
            local pos, onScreen = cam:WorldToViewportPoint(hrp.Position)
            local line = drawingCache[plr]
            if not st.tracers or not onScreen then
                if line then
                    line.Visible = false
                end
                return
            end
            if not line then
                line = Drawing.new("Line")
                line.Thickness = 1
                line.Transparency = 0.75
                drawingCache[plr] = line
            end
            local vp = cam.ViewportSize
            line.From = Vector2.new(vp.X / 2, vp.Y)
            line.To = Vector2.new(pos.X, pos.Y)
            line.Color = colorFor(plr)
            line.Visible = true
            e.tracer = line
        end

        -- ------------------------------------------------------------ 物体 ESP（宝箱 / 载具）
        -- 原脚本用 Highlight 标注（不是方框），名字按小写完全匹配这三/三个：
        --   宝箱：Chest / TreasureChest / Treasure  → 金色 E0A93B
        --   载具：Boat / Vehicle / Ship             → 蓝色 3B82E0
        local OBJ_GROUPS = {
            chest = {
                color = Color3.fromHex("E0A93B"),
                names = { chest = true, treasurechest = true, treasure = true },
            },
            vehicle = {
                color = Color3.fromHex("3B82E0"),
                names = { boat = true, vehicle = true, ship = true },
            },
        }
        local objMark = {}

        local function clearObjEsp()
            for _, hl in pairs(objMark) do
                pcall(function()
                    hl:Destroy()
                end)
            end
            objMark = {}
        end

        local function markObject(obj, color)
            if objMark[obj] then
                return false
            end
            local ok, hl = pcall(function()
                local h = Instance.new("Highlight")
                h.Name = "esp-obj"
                h.FillColor = color
                h.OutlineColor = color
                h.FillTransparency = 0.5
                h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
                h.Parent = obj
                return h
            end)
            if ok and hl then
                objMark[obj] = hl
                return true
            end
            return false
        end

        local function scanObjects()
            if not mod.enabled then
                return
            end
            local want = {}
            if st.chestEsp then
                want[#want + 1] = OBJ_GROUPS.chest
            end
            if st.vehicleEsp then
                want[#want + 1] = OBJ_GROUPS.vehicle
            end

            if #want == 0 then
                if next(objMark) then
                    clearObjEsp()
                end
                return
            end

            local function groupOf(name)
                local low = string.lower(tostring(name))
                for gi = 1, #want do
                    if want[gi].names[low] then
                        return want[gi]
                    end
                end
                return nil
            end

            local ok, list = pcall(function()
                return workspace:GetDescendants()
            end)
            if ok and list then
                for i = 1, #list do
                    local d = list[i]
                    if d:IsA("Model") or d:IsA("BasePart") then
                        local g = groupOf(d.Name)
                        if g then
                            markObject(d, g.color)
                        end
                    end
                end
            end

            -- 目标消失或那一类被关掉的就撤掉
            for obj, hl in pairs(objMark) do
                if not obj.Parent or not groupOf(obj.Name) then
                    pcall(function()
                        hl:Destroy()
                    end)
                    objMark[obj] = nil
                end
            end
        end

        mod.__clearObjEsp = clearObjEsp
        mod.__scanObjects = scanObjects

        mod.__refresh = function()
            if not mod.enabled then
                return
            end
            local myChar = LocalPlayer.Character
            local myHRP = Util.getHRP()
            local myPos = myHRP and myHRP.Position
            for _, plr in ipairs(Players:GetPlayers()) do
                if plr ~= LocalPlayer and plr.Character and plr.Character ~= myChar then
                    local e, hrp = ensureEntry(plr)
                    if e and hrp then
                        local dist = myPos and (hrp.Position - myPos).Magnitude or 0
                        local inRange = dist <= st.distance
                        if e.highlight then
                            e.highlight.Enabled = inRange and st.master and st.highlight
                        end
                        if e.billboard then
                            e.billboard.Enabled = inRange and st.master and st.names
                        end
                        if inRange and st.master and st.tracers then
                            updateTracer(plr, hrp, e)
                        elseif drawingCache[plr] then
                            drawingCache[plr].Visible = false
                        end
                    end
                else
                    cleanupEntry(plr)
                    if drawingCache[plr] then
                        drawingCache[plr]:Remove()
                        drawingCache[plr] = nil
                    end
                end
            end
        end

        local objTick = 0
        task.spawn(function()
            while isAlive() do
                task.wait(0.25)
                if mod.enabled then
                    safe(mod.__refresh)
                    -- 只有开了宝箱/载具透视才扫全图，而且 5 秒一次
                    if st.chestEsp or st.vehicleEsp then
                        objTick = objTick + 1
                        if objTick >= 20 then
                            objTick = 0
                            safe(scanObjects)
                        end
                    else
                        objTick = 0
                    end
                end
            end
        end)

        on(Players.PlayerRemoving, function(plr)
            cleanupEntry(plr)
            if drawingCache[plr] then
                safe(function() drawingCache[plr]:Remove() end)
                drawingCache[plr] = nil
            end
        end)

        mod.__cleanupAll = cleanupAll
        mod.__ensureOverlay = ensureOverlay

        mod.api = {
            refresh = function()
                safe(mod.__refresh)
                safe(scanObjects)
            end,
            clear = cleanupAll,
            scanObjects = scanObjects,
        }
    end,

    enable = function(c, mod)
        if mod.__refresh then
            safe(mod.__refresh)
        end
        if mod.__scanObjects then
            safe(mod.__scanObjects)
        end
    end,

    disable = function(c, mod)
        if mod.__cleanupAll then
            mod.__cleanupAll()
        end
        if mod.__clearObjEsp then
            safe(mod.__clearObjEsp)
        end
    end,

    build = function(section, ui, mod)
        local st = mod.state

        ui:Toggle(section, "玩家 ESP 总开关（控制下面三项）", st.master, function(on)
            st.master = on
            Store:set("visuals.master", on)
            if mod.__refresh then
                safe(mod.__refresh)
            end
        end)

        ui:Toggle(section, "玩家高亮", st.highlight, function(on)
            st.highlight = on
            Store:set("visuals.highlight", on)
        end)
        ui:Toggle(section, "显示名字", st.names, function(on)
            st.names = on
            Store:set("visuals.names", on)
        end)
        ui:Toggle(section, "屏幕追踪线", st.tracers, function(on)
            st.tracers = on
            Store:set("visuals.tracers", on)
            if not on then
                -- 仅隐藏线条，保留高亮/名字；真正的绘制对象在下一次刷新时统一处理
                if mod.__refresh then
                    safe(mod.__refresh)
                end
            end
        end)
        ui:Slider(section, "最大显示距离", 100, 5000, 50, st.distance, function(v)
            st.distance = v
            Store:set("visuals.distance", v)
        end)
        ui:Button(section, "按队伍颜色 / 固定红色", function()
            st.colorMode = (st.colorMode == "team") and "static" or "team"
            Notify.push("颜色模式：" .. (st.colorMode == "team" and "跟随队伍" or "固定红色"), "info")
        end)

        ui:Toggle(section, "宝箱 ESP（金色高亮）", st.chestEsp, function(on)
            st.chestEsp = on
            Store:set("visuals.chestEsp", on)
            if mod.__clearObjEsp then
                safe(mod.__clearObjEsp)
            end
        end)
        ui:Toggle(section, "载具 ESP（蓝色高亮）", st.vehicleEsp, function(on)
            st.vehicleEsp = on
            Store:set("visuals.vehicleEsp", on)
            if mod.__clearObjEsp then
                safe(mod.__clearObjEsp)
            end
        end)
    end,
})

--===============================================================================================
-- 12. 模块：World & Physics（原 UtilityWidget-world-physics）
--===============================================================================================
Registry.register({
    id = "physics",
    alias = "世界",
    name = "世界与物理",
    desc = "全亮、清水、重力、时间与水流",

    state = {
        fullbright = false,
        clearWater = false,
        gravity = 196.2,
        clockTime = 14,      -- 原脚本：slider-time 直接设 ClockTime，范围 0–24
        waterSpeed = 1,      -- 原脚本：水流倍率，范围 -10–10，实际速度 = 25 × 倍率
        waterGod = false,
    },

    init = function(c, mod)
        local st = mod.state
        local savedLighting, savedWater

        local function applyFullbright(on)
            if on then
                if not savedLighting then
                    savedLighting = {
                        Brightness = Lighting.Brightness,
                        Ambient = Lighting.Ambient,
                        OutdoorAmbient = Lighting.OutdoorAmbient,
                        FogEnd = Lighting.FogEnd,
                        GlobalShadows = Lighting.GlobalShadows,
                    }
                end
                Lighting.Brightness = 2
                Lighting.Ambient = Color3.fromRGB(178, 178, 178)
                Lighting.OutdoorAmbient = Color3.fromRGB(178, 178, 178)
                Lighting.FogEnd = 1000000
                Lighting.GlobalShadows = false
            elseif savedLighting then
                for k, v in pairs(savedLighting) do
                    pcall(function()
                        Lighting[k] = v
                    end)
                end
                savedLighting = nil
            end
        end

        local function applyWater(on)
            local terrain = workspace:FindFirstChildOfClass("Terrain")
            if not terrain then
                return
            end
            if on then
                if not savedWater then
                    savedWater = {
                        WaterTransparency = terrain.WaterTransparency,
                        WaterReflectance = terrain.WaterReflectance,
                        WaterWaveSize = terrain.WaterWaveSize,
                    }
                end
                terrain.WaterTransparency = 0.95
                terrain.WaterReflectance = 0
                terrain.WaterWaveSize = 0
            elseif savedWater then
                for k, v in pairs(savedWater) do
                    pcall(function()
                        terrain[k] = v
                    end)
                end
                savedWater = nil
            end
        end

        -- 时间：原脚本是直接设 Lighting.ClockTime（0–24），不是流速倍率
        local function applyClock(v)
            local ok = pcall(function()
                Lighting.ClockTime = tonumber(v) or 14
            end)
            return ok
        end
        mod.__applyClock = applyClock

        -- 水流：原脚本是倍率，实际推力 = 25 × 倍率；±10 视为无穷
        local WATER_BASE = 25
        local WATER_INF = 9999999827968
        local WATER_LIMIT = 10

        local function applyWaterSpeed(v)
            local f = tonumber(v) or 1
            local sand
            safe(function()
                sand = workspace:FindFirstChild("Sand")
            end)
            if not sand or not sand:IsA("BasePart") then
                return false
            end
            local speed
            if f >= WATER_LIMIT then
                speed = WATER_INF
            elseif f <= -WATER_LIMIT then
                speed = -WATER_INF
            else
                speed = WATER_BASE * f
            end
            local ok = pcall(function()
                sand.AssemblyLinearVelocity = Vector3.new(0, 0, speed)
            end)
            return ok
        end
        mod.__applyWaterSpeed = applyWaterSpeed

        -- 水上无敌：把水面整体挪走，角色掉不进去（参考脚本的 water-godmode 就是这么做的）
        local waterSaved
        local function applyWaterGod(on)
            if on then
                local targets = {}
                safe(function()
                    local w = workspace:FindFirstChild("Water")
                    if w then
                        targets[#targets + 1] = w
                    end
                    local bs = workspace:FindFirstChild("BoatStages")
                    local ns = bs and bs:FindFirstChild("NormalStages")
                    local fs = ns and ns:FindFirstChild("ForestStage")
                    local fw = fs and fs:FindFirstChild("Water")
                    if fw then
                        targets[#targets + 1] = fw
                    end
                end)
                if #targets == 0 then
                    return false
                end
                waterSaved = waterSaved or {}
                for i = 1, #targets do
                    local w = targets[i]
                    if w:IsA("BasePart") and not waterSaved[w] then
                        waterSaved[w] = w.CFrame
                        pcall(function()
                            -- 原脚本把水面搬到 CFrame.new(0, -1000069, 0)
                            w.CFrame = CFrame.new(0, -1000069, 0)
                        end)
                    end
                end
                return true
            end
            for w, cf in pairs(waterSaved or {}) do
                if w.Parent then
                    pcall(function()
                        w.CFrame = cf
                    end)
                end
            end
            waterSaved = nil
            return true
        end
        mod.__applyWaterGod = applyWaterGod

        mod.__applyFullbright = applyFullbright
        mod.__applyWater = applyWater

        mod.api = {
            fullbright = applyFullbright,
            clearWater = applyWater,
            waterGod = applyWaterGod,
            waterSpeed = applyWaterSpeed,
            clock = applyClock,
            setGravity = function(v)
                st.gravity = v
                safe(function()
                    workspace.Gravity = v
                end)
            end,
        }
    end,

    enable = function(c, mod)
        if mod.state.fullbright then
            mod.__applyFullbright(true)
        end
        if mod.state.clearWater then
            mod.__applyWater(true)
        end
        if mod.state.waterGod and mod.__applyWaterGod then
            mod.__applyWaterGod(true)
        end
        safe(function()
            workspace.Gravity = mod.state.gravity
        end)
        if mod.__applyClock then
            mod.__applyClock(mod.state.clockTime)
        end
        if mod.__applyWaterSpeed then
            mod.__applyWaterSpeed(mod.state.waterSpeed)
        end
    end,

    disable = function(c, mod)
        mod.__applyFullbright(false)
        mod.__applyWater(false)
        if mod.__applyWaterGod then
            mod.__applyWaterGod(false)
        end
        if mod.__applyWaterSpeed then
            mod.__applyWaterSpeed(0)
        end
        safe(function()
            workspace.Gravity = 196.2
        end)
    end,

    build = function(section, ui, mod)
        local st = mod.state
        ui:Toggle(section, "全亮（去雾/去阴影）", st.fullbright, function(on)
            st.fullbright = on
            Store:set("physics.fullbright", on)
            mod.__applyFullbright(on)
        end)
        ui:Toggle(section, "水面透明", st.clearWater, function(on)
            st.clearWater = on
            Store:set("physics.clearWater", on)
            mod.__applyWater(on)
        end)
        ui:Slider(section, "重力", 0, 300, 1, st.gravity, function(v)
            st.gravity = v
            Store:set("physics.gravity", v)
            safe(function()
                workspace.Gravity = v
            end)
        end)

        ui:Button(section, "零重力（重力设为 0）", function()
            st.gravity = 0
            Store:set("physics.gravity", 0)
            safe(function()
                workspace.Gravity = 0
            end)
            Notify.push("已设为零重力，容器会飘起来", "warning")
        end)

        ui:Slider(section, "时间（0–24 点）", 0, 24, 0.25, st.clockTime, function(v)
            st.clockTime = v
            Store:set("physics.clockTime", v)
            mod.__applyClock(v)
        end)

        -- 原脚本用倍率：1 = 常规推力（25），0 = 静止，±10 = 视为无穷
        ui:Slider(section, "水流倍率（1 = 常规，0 = 静止）", -10, 10, 0.1, st.waterSpeed, function(v)
            st.waterSpeed = v
            Store:set("physics.waterSpeed", v)
            if not mod.__applyWaterSpeed(v) then
                Notify.push("找不到 workspace.Sand，当前场景没有水流", "warning")
            end
        end)

        ui:Toggle(section, "水上无敌（把水面挪走）", st.waterGod, function(on)
            st.waterGod = on
            Store:set("physics.waterGod", on)
            if not mod.__applyWaterGod(on) and on then
                Notify.push("找不到 Water 部件，本场景没有水面", "warning")
            end
        end)
    end,
})

--===============================================================================================
-- 13. 模块：Teleport（原 UtilityWidget-teleportation）
--===============================================================================================
Registry.register({
    id = "teleport",
    alias = "传送",
    name = "传送",
    desc = "出生点、关卡、点击传送、路点",

    state = {
        clickTp = false,
        waypoints = {},
    },

    init = function(c, mod)
        local st = mod.state

        local function tpTo(pos)
            local hrp = Util.getHRP()
            if not hrp then
                Notify.push("角色未就绪", "warning")
                return false
            end
            hrp.CFrame = CFrame.new(pos + Vector3.new(0, 4, 0))
            return true
        end

        local function toSpawn()
            local spawn = workspace:FindFirstChildOfClass("SpawnLocation")
            if spawn then
                tpTo(spawn.Position)
                return true, "已传送到出生点"
            end
            Notify.push("未找到出生点", "warning")
            return false
        end

        local function listStages()
            local found = {}
            for _, obj in ipairs(workspace:GetDescendants()) do
                local name = obj.Name
                -- 原脚本除 Stage N 外还认 Checkpoint N，这里一并匹配
                local n = string.match(name, "^[Ss]tage%s*(%d+)$")
                    or string.match(name, "^[Cc]heckpoint%s*(%d+)$")
                if n then
                    local base = obj:IsA("BasePart") and obj or obj:FindFirstChildWhichIsA("BasePart")
                    if base then
                        found[#found + 1] = { num = tonumber(n), part = base, name = name }
                    end
                end
            end
            table.sort(found, function(a, b)
                return a.num < b.num
            end)
            return found
        end

        -- 终点宝箱：按原脚本的命名列表逐个找，最后回落到 GoldenChest 的触发点
        local function findEndChest()
            local names = { "EndChest", "End Chest", "FinalChest", "GoldenChest" }
            for i = 1, #names do
                local obj
                safe(function()
                    obj = workspace:FindFirstChild(names[i], true)
                end)
                if obj then
                    local part
                    if obj:IsA("BasePart") then
                        part = obj
                    else
                        safe(function()
                            part = obj:FindFirstChildWhichIsA("BasePart", true)
                        end)
                    end
                    if part then
                        return part
                    end
                end
            end
            local trigger
            safe(function()
                local bs = workspace:FindFirstChild("BoatStages")
                local ns = bs and bs:FindFirstChild("NormalStages")
                local te = ns and ns:FindFirstChild("TheEnd")
                local gc = te and te:FindFirstChild("GoldenChest")
                local tr = gc and gc:FindFirstChild("Trigger")
                if tr and tr:IsA("BasePart") then
                    trigger = tr
                end
            end)
            return trigger
        end

        local function toStage(num)
            for _, s in ipairs(listStages()) do
                if s.num == num then
                    tpTo(s.part.Position)
                    return true
                end
            end
            Notify.push("未找到第 " .. tostring(num) .. " 关", "warning")
            return false
        end

        local function stageList()
            local out = {}
            for _, s in ipairs(listStages()) do
                out[#out + 1] = s.num
            end
            return out
        end

        -- 点击传送
        local clickConn
        local function setClickTp(on)
            if on and not clickConn then
                clickConn = UserInputService.InputBegan:Connect(function(input, processed)
                    if processed then
                        return
                    end
                    if input.UserInputType ~= Enum.UserInputType.MouseButton1 then
                        return
                    end
                    if not st.clickTp or not mod.enabled then
                        return
                    end
                    safe(function()
                        local cam = workspace.CurrentCamera
                        local loc = UserInputService:GetMouseLocation()
                        local ray = cam:ViewportPointToRay(loc.X, loc.Y)
                        local params = RaycastParams.new()
                        local ok = pcall(function()
                            params.FilterType = Enum.RaycastFilterType.Exclude
                        end)
                        if not ok then
                            pcall(function()
                                params.FilterType = Enum.RaycastFilterType.Blacklist
                            end)
                        end
                        local char = LocalPlayer.Character
                        params.FilterDescendantsInstances = char and { char } or {}
                        local hit = workspace:Raycast(ray.Origin, ray.Direction * 4000, params)
                        if hit then
                            tpTo(hit.Position)
                        end
                    end)
                end)
            elseif not on and clickConn then
                clickConn:Disconnect()
                clickConn = nil
            end
        end

        mod.__setClickTp = setClickTp

        -- 队伍区域传送：原脚本 7 个区域按钮，按区域对象名找，传送到其 CFrame + 4
        local TEAM_ZONES = {
            { key = "white",   label = "White",   names = { "WhiteZone", "White Zone" } },
            { key = "red",     label = "Red",     names = { "Really redZone", "Really red Zone", "RedZone", "Red Zone" } },
            { key = "blue",    label = "Blue",    names = { "Really blueZone", "Really blue Zone", "BlueZone", "Blue Zone" } },
            { key = "green",   label = "Green",   names = { "CamoZone", "GreenZone", "Green Zone" } },
            { key = "yellow",  label = "Yellow",  names = { "New YellerZone", "New Yeller Zone", "YellowZone", "Yellow Zone" } },
            { key = "magenta", label = "Magenta", names = { "MagentaZone", "Magenta Zone" } },
            { key = "black",   label = "Black",   names = { "BlackZone", "Black Zone" } },
        }

        local function toZone(key)
            local entry
            for i = 1, #TEAM_ZONES do
                if TEAM_ZONES[i].key == key then
                    entry = TEAM_ZONES[i]
                    break
                end
            end
            if not entry then
                return false, "未知区域"
            end
            local want = {}
            for i = 1, #entry.names do
                want[string.lower(entry.names[i])] = true
            end
            local found
            local ok, list = pcall(function()
                return workspace:GetDescendants()
            end)
            if ok and list then
                for i = 1, #list do
                    local d = list[i]
                    if want[string.lower(d.Name)] then
                        if d:IsA("BasePart") then
                            found = d.CFrame
                            break
                        elseif d:IsA("Model") then
                            local pivot
                            pcall(function()
                                pivot = d:GetPivot()
                            end)
                            if pivot then
                                found = pivot
                                break
                            end
                        end
                    end
                end
            end
            if not found then
                return false, "这个地图里没有 " .. entry.label .. " 区域"
            end
            tpTo(found.Position)
            return true
        end
        mod.__toZone = toZone
        mod.__teamZones = TEAM_ZONES

        mod.api = {
            toSpawn = toSpawn,
            toStage = toStage,
            toZone = toZone,
            stages = stageList,

            toEndChest = function()
                local part = findEndChest()
                if not part then
                    Notify.push("没找到终点宝箱", "warning")
                    return false
                end
                tpTo(part.Position)
                return true
            end,


            saveWaypoint = function(name)
                local hrp = Util.getHRP()
                if not hrp then
                    return false
                end
                name = name or ("路点" .. tostring(#st.waypoints + 1))
                st.waypoints[#st.waypoints + 1] = {
                    name = name,
                    pos = { hrp.Position.X, hrp.Position.Y, hrp.Position.Z },
                }
                Store:set("teleport.waypoints", st.waypoints)
                Notify.push("已保存路点：" .. name, "success")
                return true
            end,

            gotoWaypoint = function(index)
                local wp = st.waypoints[index]
                if not wp then
                    return false
                end
                return tpTo(Vector3.new(wp.pos[1], wp.pos[2], wp.pos[3]))
            end,

            clearWaypoints = function()
                st.waypoints = {}
                Store:set("teleport.waypoints", st.waypoints)
            end,
        }
    end,

    enable = function(c, mod)
        if mod.state.clickTp then
            mod.__setClickTp(true)
        end
    end,

    disable = function(c, mod)
        mod.__setClickTp(false)
    end,

    build = function(section, ui, mod)
        local st = mod.state

        ui:Button(section, "传送到出生点", function()
            mod.api.toSpawn()
        end)

        local stageRow = ui:List(section, 96)
        local scanning = false
        local function refreshStages()
            if scanning then
                return
            end
            scanning = true
            ui:ClearList(stageRow)
            ui:LoadingRow(stageRow, "正在扫描关卡目标…")
            task.spawn(function()
                task.wait(0.05)   -- 先让加载态渲染出来，再执行阻塞扫描
                local stages = mod.api.stages()
                ui:ClearList(stageRow)
                scanning = false
                if #stages == 0 then
                    ui:EmptyHint(stageRow, "没有找到关卡目标", "工作区里没有名为 Stage 的对象")
                    return
                end
                for i, num in ipairs(stages) do
                    ui:ListButton(stageRow, "第 " .. tostring(num) .. " 关", function()
                        mod.api.toStage(num)
                    end, i)
                end
            end)
        end
        refreshStages()
        ui:Button(section, "重新扫描关卡目标", refreshStages)
        ui:Button(section, "传送到终点宝箱", function()
            mod.api.toEndChest()
        end)

        -- 原脚本的 7 个队伍区域按钮
        local zoneRow = ui:List(section, 130)
        local zones = mod.__teamZones or {}
        if #zones == 0 then
            ui:EmptyHint(zoneRow, "没有区域按钮", "这是一个异常状态，请重新执行脚本")
        else
            for i = 1, #zones do
                local z = zones[i]
                ui:ListButton(zoneRow, z.label .. " 区域", function()
                    local ok, msg = mod.api.toZone(z.key)
                    if not ok then
                        Notify.push(msg, "warning")
                    end
                end, i)
            end
        end

        ui:Toggle(section, "点击地面传送", st.clickTp, function(on)
            st.clickTp = on
            Store:set("teleport.clickTp", on)
            mod.__setClickTp(on)
        end)

        ui:Button(section, "保存当前位置为路点", function()
            mod.api.saveWaypoint()
        end)

        local wpRow = ui:List(section, 96)
        local function refreshWaypoints()
            ui:ClearList(wpRow)
            if #st.waypoints == 0 then
                ui:EmptyHint(wpRow, "还没有保存路点", "站到目标位置后，点上方按钮添加")
                return
            end
            for i, wp in ipairs(st.waypoints) do
                ui:ListButton(wpRow, wp.name, function()
                    mod.api.gotoWaypoint(i)
                end, i)
            end
        end
        refreshWaypoints()
        ui:Button(section, "清空路点", function()
            mod.api.clearWaypoints()
            refreshWaypoints()
        end)

        mod.__refreshWaypoints = refreshWaypoints
    end,
})

--===============================================================================================
-- 14. 模块：Server Hop（原 UtilityWidget-server-hop）
--===============================================================================================
Registry.register({
    id = "serverhop",
    alias = "换服",
    name = "服务器切换",
    desc = "服务器列表、跳服、重进",

    state = {
        maxPlayers = 30,
        sortMode = "players",   -- players = 人最少优先；ping = 延迟最低优先
    },

    init = function(c, mod)
        local st = mod.state

        local function getJobId()
            return safe(function()
                return game.JobId
            end) or ""
        end

        local function rejoin()
            local pid = game.PlaceId
            safe(function()
                TeleportService:Teleport(pid, LocalPlayer)
            end)
        end

        local function fetchServers()
            local placeId = game.PlaceId
            local url = string.format(
                "https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Asc&limit=100",
                placeId
            )
            local res, err = Util.httpRequest({ Url = url, Method = "GET" })
            if not res then
                return nil, err
            end
            if res.StatusCode ~= 200 or type(res.Body) ~= "string" then
                return nil, "接口返回异常"
            end
            local ok, decoded = pcall(function()
                return HttpService:JSONDecode(res.Body)
            end)
            if not ok or type(decoded) ~= "table" then
                return nil, "数据解析失败"
            end
            local list = {}
            for _, s in ipairs(decoded.data or {}) do
                if s.id and s.id ~= getJobId() and (s.playing or 0) < (s.maxPlayers or 0) then
                    list[#list + 1] = {
                        id = s.id,
                        playing = s.playing or 0,
                        max = s.maxPlayers or 0,
                        ping = s.ping,
                    }
                end
            end
            table.sort(list, function(a, b)
                if st.sortMode == "ping" then
                    local pa = tonumber(a.ping) or 9999
                    local pb = tonumber(b.ping) or 9999
                    if pa ~= pb then
                        return pa < pb
                    end
                end
                return a.playing < b.playing
            end)
            return list
        end

        local function join(jobId)
            local ok = pcall(function()
                TeleportService:TeleportToPlaceInstance(game.PlaceId, jobId, LocalPlayer)
            end)
            if not ok then
                Notify.push("传送失败（可能被服务端拒绝）", "error")
            end
            return ok
        end

        mod.api = {
            rejoin = rejoin,
            servers = fetchServers,
            join = join,

            hop = function()
                local list, err = fetchServers()
                if not list then
                    Notify.push("获取服务器失败：" .. tostring(err), "error")
                    return false
                end
                if #list == 0 then
                    Notify.push("没有可用服务器", "warning")
                    return false
                end
                return join(list[1].id)
            end,
        }
    end,

    enable = function() end,
    disable = function() end,

    build = function(section, ui, mod)
        ui:Label(section, "换服功能需要执行器支持网络请求，否则不会返回服务器列表。")

        ui:Button(section, "一键跳到人最少的服务器", function()
            mod.api.hop()
        end)

        local list = ui:List(section, 150)
        local loading = false
        local function render()
            if loading then
                return
            end
            loading = true
            ui:ClearList(list)
            ui:LoadingRow(list, "正在获取服务器列表…")
            task.spawn(function()
                task.wait(0.05)   -- 先渲染加载态，再发起阻塞请求
                local servers, err = mod.api.servers()
                ui:ClearList(list)
                loading = false
                if not servers then
                    ui:EmptyHint(list, "获取服务器列表失败", tostring(err))
                    return
                end
                if #servers == 0 then
                    ui:EmptyHint(list, "没有可用的服务器", "稍后再试，或直接重新加入当前服务器")
                    return
                end
                for i = 1, math.min(#servers, 25) do
                    local s = servers[i]
                    local label
                    if tonumber(s.ping) then
                        label = string.format("在线 %d / %d 人   延迟 %d ms   编号 %s",
                            s.playing, s.max, s.ping, string.sub(s.id, 1, 8))
                    else
                        label = string.format("在线 %d / %d 人   编号 %s",
                            s.playing, s.max, string.sub(s.id, 1, 8))
                    end
                    ui:ListButton(list, label, function()
                        mod.api.join(s.id)
                    end, i)
                end
            end)
        end

        ui:Button(section, "刷新服务器列表", render)
        ui:Button(section, "切换排序（人数 / 延迟）", function()
            local st = mod.state
            st.sortMode = (st.sortMode == "players") and "ping" or "players"
            Store:set("serverhop.sortMode", st.sortMode)
            Notify.push("排序方式：" .. (st.sortMode == "players" and "人最少优先" or "延迟最低优先"), "info")
            render()
        end)
        ui:Button(section, "重新加入当前服务器", function()
            mod.api.rejoin()
        end)
    end,
})

--===============================================================================================
-- 15. 模块：Tools & Modifiers（原 UtilityWidget-tools-modifiers）
--===============================================================================================
Registry.register({
    id = "tools",
    alias = "工具",
    name = "工具与修改器",
    desc = "隔空取物、删除、缩放（仅本地可见）",

    state = {
        telekinesis = false,
        scaleStep = 1.25,
    },

    init = function(c, mod)
        local st = mod.state
        local held = nil
        local bodyPos, bodyGyro
        local useCFrame = false
        local rayParams
        local filterList = {}
        local filterChar

        -- 射线参数复用：老实现每帧 new 一个 RaycastParams + 一张表，纯粹给 GC 添负担
        local function ensureParams()
            if not rayParams then
                local p = RaycastParams.new()
                local ok = pcall(function()
                    p.FilterType = Enum.RaycastFilterType.Exclude
                end)
                if not ok then
                    pcall(function()
                        p.FilterType = Enum.RaycastFilterType.Blacklist
                    end)
                end
                rayParams = p
            end
            local char = LocalPlayer.Character
            if char ~= filterChar then
                filterChar = char
                filterList = char and { char } or {}
                rayParams.FilterDescendantsInstances = filterList
            end
            return rayParams
        end

        local function mouseRay()
            local cam = workspace.CurrentCamera
            if not cam then
                return nil
            end
            local loc = UserInputService:GetMouseLocation()
            local ray = cam:ViewportPointToRay(loc.X, loc.Y)
            return workspace:Raycast(ray.Origin, ray.Direction * 2000, ensureParams())
        end

        local function hoveredPart()
            local hit = mouseRay()
            return hit and hit.Instance or nil
        end

        local function refreshStatus()
            local refs = mod.__refs
            if not refs or not refs.hold then
                return
            end
            if held then
                refs.hold.Text = string.format("抓着：%s（%s）", tostring(held.Name),
                    useCFrame and "本地移动" or "物理拖拽")
            else
                refs.hold.Text = "当前没有抓着东西"
            end
        end

        -- 原脚本的收尾：卸下约束，物体回到正常物理
        local function releaseHeld()
            if bodyPos then
                pcall(function()
                    bodyPos:Destroy()
                end)
                bodyPos = nil
            end
            if bodyGyro then
                pcall(function()
                    bodyGyro:Destroy()
                end)
                bodyGyro = nil
            end
            held = nil
            useCFrame = false
            refreshStatus()
        end

        -- 抓取：和原脚本一样优先抓方块模型里的 PPart，
        -- 再用 BodyPosition + BodyGyro 托住它（保持朝向，不被拉正）
        local function grab(part)
            releaseHeld()
            if not part or not part.Parent then
                return
            end
            held = part
            useCFrame = false

            -- 锚定件忽略物理约束，只能直接改 CFrame
            local anchored = false
            pcall(function()
                anchored = part.Anchored == true
            end)
            if anchored then
                useCFrame = true
                return
            end

            local ok = pcall(function()
                bodyPos = inst("BodyPosition", {
                    Name = "OnyxTKPos",
                    MaxForce = Vector3.new(1e9, 1e9, 1e9),
                    P = 20000,
                    D = 800,
                    Position = part.Position,
                }, part)
                bodyGyro = inst("BodyGyro", {
                    Name = "OnyxTKGyro",
                    MaxTorque = Vector3.new(1e9, 1e9, 1e9),
                    CFrame = part.CFrame,
                }, part)
            end)
            if not ok or not bodyPos or not bodyGyro then
                bodyPos = nil
                bodyGyro = nil
                useCFrame = true
            end
            refreshStatus()
        end

        -- ---------------------------------------------------------------- 装备式抓取
        -- 原脚本的做法：开启时往背包塞一个 Tool（RequiresHandle = false），
        -- 装备后按住左键才生效，卸下工具立即松手。这样不会和手里的其它工具抢点击。
        local TOOL_NAME = "Telekinesis"
        local tool
        local dragConn

        local function refreshTool()
            local refs = mod.__refs
            if not refs or not refs.tool then
                return
            end
            local state
            if not tool or not tool.Parent then
                state = "未创建（开启后出现在背包）"
            elseif tool.Parent == LocalPlayer.Character then
                state = "已装备，按住左键拖动"
            elseif tool.Parent:IsA("Backpack") then
                state = "在背包里，装备后可用"
            else
                state = "已丢失，重新开启可恢复"
            end
            refs.tool.Text = "Telekinesis：" .. state
        end

        local function stopDrag()
            if dragConn then
                pcall(function()
                    dragConn:Disconnect()
                end)
                dragConn = nil
            end
            releaseHeld()
        end

        local function moveHeld()
            local part = held
            if not part then
                return
            end
            if not mod.enabled then
                stopDrag()
                return
            end
            if not part.Parent then
                stopDrag()
                return
            end

            local cam = workspace.CurrentCamera
            if not cam then
                return
            end
            local loc = UserInputService:GetMouseLocation()
            local ray = cam:ViewportPointToRay(loc.X, loc.Y)
            local origin = cam.CFrame.Position
            -- 原脚本：距离取"物体到相机"的当前距离，再沿鼠标射线推同样远
            local dist = (part.Position - origin).Magnitude
            local target = origin + ray.Direction * dist

            if useCFrame or not bodyPos or not bodyPos.Parent then
                -- 兜底：直接改位置但保留朝向，避免方块被"扶正"
                local rot = part.CFrame - part.CFrame.Position
                local ok = pcall(function()
                    part.CFrame = CFrame.new(target) * rot
                end)
                if not ok then
                    part.CFrame = CFrame.new(target)
                end
            else
                bodyPos.Position = target
            end
        end

        local function startDrag(part)
            if dragConn then
                pcall(function()
                    dragConn:Disconnect()
                end)
                dragConn = nil
            end
            grab(part)
            if not held then
                return
            end
            dragConn = on(RunService.RenderStepped, moveHeld)
        end

        local function destroyTool()
            stopDrag()
            if tool then
                pcall(function()
                    tool:Destroy()
                end)
                tool = nil
            end
            refreshTool()
        end

        local function ensureTool()
            if not mod.enabled or not st.telekinesis then
                return nil
            end
            if tool and tool.Parent then
                refreshTool()
                return tool
            end

            local bp
            pcall(function()
                bp = LocalPlayer:FindFirstChildOfClass("Backpack")
            end)
            if not bp then
                return nil
            end

            local t = inst("Tool", {
                Name = TOOL_NAME,
                RequiresHandle = false,
                CanBeDropped = false,
                ToolTip = "装备后按住左键拖动方块",
            }, bp)
            if not t then
                return nil
            end
            tool = t

            t.Activated:Connect(function()
                if not mod.enabled or not st.telekinesis then
                    return
                end
                local hit = mouseRay()
                if not hit then
                    return
                end
                local part = hit.Instance
                if not part or not part:IsA("BasePart") then
                    return
                end
                -- 命中方块模型时改抓它的 PPart，和原脚本一致
                local want
                pcall(function()
                    local model = part:FindFirstAncestorOfClass("Model")
                    local cand = model and model:FindFirstChild("PPart")
                    if cand and cand:IsA("BasePart") then
                        want = cand
                    end
                end)
                if want then
                    part = want
                end
                startDrag(part)
            end)

            t.Deactivated:Connect(stopDrag)
            t.Unequipped:Connect(function()
                stopDrag()
                refreshTool()
            end)
            t.Equipped:Connect(refreshTool)

            refreshTool()
            return t
        end

        local function startTelekinesis()
            ensureTool()
            refreshTool()
            return tool ~= nil
        end

        local function stopTelekinesis()
            destroyTool()
        end

        -- 重生后背包会重建，工具要重新发一个
        on(LocalPlayer.CharacterAdded, function()
            if not st.telekinesis or not mod.enabled then
                return
            end
            task.delay(0.8, function()
                if st.telekinesis and mod.enabled then
                    ensureTool()
                end
            end)
        end)

        mod.__startTelekinesis = startTelekinesis
        mod.__stopTelekinesis = stopTelekinesis
        mod.__ensureTool = ensureTool

        mod.api = {
            deleteHovered = function()
                local p = hoveredPart()
                if p and not p:IsDescendantOf(LocalPlayer.Character or game) then
                    safe(function() p:Destroy() end)
                    Notify.push("已删除（仅本地可见）", "info")
                    return true
                end
                Notify.push("未瞄准有效部件", "warning")
                return false
            end,

            scaleHovered = function(factor)
                local p = hoveredPart()
                if not p or not p:IsA("BasePart") then
                    Notify.push("未瞄准有效部件", "warning")
                    return false
                end
                safe(function()
                    p.Size = p.Size * (factor or st.scaleStep)
                end)
                return true
            end,

            status = function()
                return held and tostring(held.Name) or nil, useCFrame
            end,

            anchorHovered = function()
                local p = hoveredPart()
                if p and p:IsA("BasePart") then
                    p.Anchored = not p.Anchored
                    Notify.push("锚定状态：" .. (p.Anchored and "已固定" or "可移动"), "info")
                end
            end,
        }
    end,

    enable = function(c, mod)
        mod.__startTelekinesis()
    end,

    disable = function(c, mod)
        mod.__stopTelekinesis()
    end,

    build = function(section, ui, mod)
        local st = mod.state
        local refs = mod.__refs or {}
        mod.__refs = refs
        refs.hold = ui:Label(section, "当前没有抓着东西")
        refs.tool = ui:Label(section, "Telekinesis：未创建（开启后出现在背包）")
        ui:Label(section, "以下操作均为客户端本地效果，不会同步到服务器。")
        ui:Toggle(section, "隔空取物（装备 Telekinesis 后拖动）", st.telekinesis, function(on)
            st.telekinesis = on
            Store:set("tools.telekinesis", on)
            if on then
                if mod.__startTelekinesis() then
                    Notify.push("已把 Telekinesis 放进背包，装备后按住左键拖动", "success")
                else
                    Notify.push("没找到背包，可能角色还没加载完", "warning")
                end
            else
                mod.__stopTelekinesis()
                Notify.push("已收起 Telekinesis 工具", "info")
            end
        end)
        ui:Label(section, "开启后背包里会出现 Telekinesis（无需手柄），装备它、按住左键即可拖动；卸下或关闭开关立即松手。")
        ui:Button(section, "删除瞄准的部件", function()
            mod.api.deleteHovered()
        end)
        ui:Slider(section, "缩放倍数", 1.1, 3, 0.05, st.scaleStep, function(v)
            st.scaleStep = v
            Store:set("tools.scaleStep", v)
        end)
        ui:Button(section, "放大瞄准的部件", function()
            mod.api.scaleHovered(st.scaleStep)
        end)
        ui:Button(section, "缩小瞄准的部件", function()
            mod.api.scaleHovered(1 / st.scaleStep)
        end)
        ui:Button(section, "切换瞄准部件锚定", function()
            mod.api.anchorHovered()
        end)
    end,
})

--===============================================================================================
-- 16. 模块：Players（原 PlayersPanelController）
--===============================================================================================
Registry.register({
    id = "players",
    alias = "玩家",
    name = "玩家",
    desc = "在线玩家列表、快速定位",

    state = {},

    init = function(c, mod)
        local st = mod.state
        local refs = mod.__refs or {}
        mod.__refs = refs

        -- ---------------------------------------------------------------- 命名来源
        -- 参考脚本的做法（ReSwift 44567）：
        --   local cat = require(PlayerScripts.BlockCatalog)
        --   for _, code in ipairs(cat.order) do  local n = Data[code].Value ... end
        -- 也就是「只认游戏自己的方块目录」：目录里的 label 就是正名，
        -- 目录外的键（工具、开关）根本不会出现在列表里。
        -- 这里照这个思路：目录可用就以目录为唯一来源；不可用才退回内置名字表。
        local catalogCache, catalogTried = nil, false

        local function getCatalog()
            if catalogTried then
                return catalogCache
            end
            catalogTried = true
            pcall(function()
                local ps = LocalPlayer:FindFirstChild("PlayerScripts")
                local mc = ps and ps:FindFirstChild("BlockCatalog")
                if not mc then
                    return
                end
                local ok, got = pcall(require, mc)
                if ok and type(got) == "table"
                    and type(got.order) == "table" and type(got.blocks) == "table" then
                    catalogCache = got
                end
            end)
            return catalogCache
        end

        -- 归一化键：去空白（普通空格 / 全角空格 / 零宽字符 / 不换行空格）、
        -- 统一大小写、去掉分隔符；中文原样保留。
        -- 用来把 Data 的键和目录里的 code / label 对上（"Steel I-Beam" ↔ "steelibeam"）。
        local function keyOf(raw)
            local s = tostring(raw or "")
            s = s:gsub("\226\128\139", "")
            s = s:gsub("\194\160", "")
            s = s:gsub("\227\128\128", "")
            s = s:gsub("^%s+", "")
            s = s:gsub("%s+$", "")
            s = string.lower(s)
            s = s:gsub("[%s%-_%.\'\"%(%)%[%]%%/\\]", "")
            return s
        end

        -- 目录不可用时的兜底名字表（摘自参考脚本的方块目录）
        local BLOCK_CODES = {
            "BackWheel", "BackWheelCookie", "BackWheelMint", "BalloonBlock", "BalloonStarBlock", "Bar",
            "BoatMotor", "BoatMotorWinter", "BouncyBlock", "BowMount", "BoxingGlove", "Bread",
            "BrickBlock", "Button", "Cake", "Camera", "CameraDome", "Candle",
            "CandyBlue", "CandyOrange", "CandyPink", "CandyPurple", "CandyRed", "CandyCaneSwordMount",
            "CaneBlock", "CaneRod", "Cannon", "CannonMount", "CannonTurret", "CarSeat",
            "Chair", "CoalBlock", "ChestCommon", "ConcreteBlock", "ConcreteRod", "CornerWedge",
            "Delay", "DisplayBlock", "DragonEgg", "HarpoonDragon", "DualCaneHarpoon", "CannonEgg",
            "ChestEpic", "FabricBlock", "Firework", "FireworkA", "FireworkB", "FireworkC",
            "FireworkD", "Flag", "FrontWheel", "FrontWheelCookie", "FrontWheelMint", "Gameboard",
            "Gate", "GlassBlock", "Glue", "GoldBlock", "HarpoonGold", "GrassBlock",
            "GunMount", "HalloweenThruster", "Harpoon", "Heart", "Helm", "Hinge",
            "HugeBackWheel", "HugeFrontWheel", "HugeMotor", "IceBlock", "JackOLantern", "JetPackEaster",
            "JetPack", "JetPackStar", "JetPackSteampunk", "JetTurbine", "JetTurbineWinter", "KnightSwordMount",
            "Lamp", "LaserTurret", "ChestLegendary", "Lever", "LifePreserver", "LightBulb",
            "LightningStaffMount", "LockedDoor", "Magnet", "MarbleBlock", "MarbleRod", "Mast",
            "MegaThruster", "MetalBlock", "MetalRod", "MiniGun", "Motor", "MysteryBox",
            "NeonBlock", "Note", "ObsidianBlock", "ParachuteBlock", "PilotSeat", "PineTree",
            "Piston", "PlasticBlock", "Plushie1", "Plushie2", "Plushie3", "Plushie4",
            "Portal", "Potions", "Pumpkin", "ChestRare", "RemoteController", "Rope",
            "RustedBlock", "RustedRod", "SandBlock", "Seat", "SensorBlock", "Servo",
            "ShieldGenerator", "Sign", "SmoothWoodBlock", "SnowballTurret", "SoccerBall", "SonicJetTurbine",
            "SpikeTrap", "Spring", "Star", "Steel I-Beam", "Step", "SticksOfTNT",
            "StoneBlock", "StoneRod", "Switch", "SwitchBig", "SwordMount", "Throne",
            "Thruster", "TitaniumBlock", "TitaniumRod", "TNT", "Torch", "ToyBlock",
            "TreasureLarge", "TreasureMedium", "TreasureSmall", "Trophy1st", "Trophy2nd", "Trophy3rd",
            "TrophyMaster", "Truss", "BoatMotorUltra", "JetPackUltra", "UltraThruster", "ChestUncommon",
            "Wedge", "Window", "WinterThruster", "WoodBlock", "WoodDoor", "WoodRod",
            "WoodTrapDoor", "YellowChest",
        }

        -- 参考脚本自带一份方块目录，每条带 asset（图片）。游戏线上那份目录不一定带，
        -- 所以这里把这张表随脚本带上：目录里取不到图时按名字回落。
        local BLOCK_ICON_URLS = {
            ["BackWheel"] = "rbxassetid://4736853414", ["BackWheelCookie"] = "rbxassetid://4803870924", ["BackWheelMint"] = "rbxassetid://6228838828",
            ["BalloonStarBlock"] = "rbxassetid://1973706944", ["Balloons"] = "rbxassetid://1916437856", ["Bar"] = "rbxassetid://16088076429",
            ["BoatMotor"] = "rbxassetid://4539748155", ["BoatMotorWinter"] = "rbxassetid://4539748452", ["BouncyBlock"] = "rbxassetid://2293816241",
            ["BowMount"] = "rbxassetid://7131030442", ["BoxingGlove"] = "rbxassetid://2783557827", ["Bread"] = "rbxassetid://2102742548",
            ["BrickBlock"] = "rbxassetid://1608273751", ["Button"] = "rbxassetid://1678033905", ["Cake"] = "rbxassetid://2103921305",
            ["Camera"] = "rbxassetid://6218312341", ["CameraDome"] = "rbxassetid://6218312957", ["Candle"] = "rbxassetid://2413603938",
            ["Candy Blue"] = "rbxassetid://7781285156", ["Candy Orange"] = "rbxassetid://7781288646", ["Candy Pink"] = "rbxassetid://7781284023",
            ["Candy Purple"] = "rbxassetid://7781287748", ["Candy Red"] = "rbxassetid://7781250539", ["CandyCaneSwordMount"] = "rbxassetid://8452610423",
            ["CaneBlock"] = "rbxassetid://1298643792", ["CaneRod"] = "rbxassetid://1298644378", ["Cannon"] = "rbxassetid://845567732",
            ["CannonMount"] = "rbxassetid://7130971602", ["CannonTurret"] = "rbxassetid://3162469847", ["Car Parts"] = "rbxassetid://4736872493",
            ["CarSeat"] = "rbxassetid://1863051164", ["Chair"] = "rbxassetid://924419491", ["CoalBlock"] = "rbxassetid://4539749508",
            ["Common Chest"] = "rbxassetid://4717826099", ["ConcreteBlock"] = "rbxassetid://845565990", ["ConcreteRod"] = "rbxassetid://845564596",
            ["Cookie Wheels Pack"] = "rbxassetid://8135145252", ["CornerWedge"] = "rbxassetid://845567909", ["Delay"] = "rbxassetid://7743806268",
            ["DisplayBlock"] = "rbxassetid://99548986118906", ["Dragon Egg"] = "rbxassetid://4742940542", ["Dragon Harpoon"] = "rbxassetid://5740994229",
            ["Dual Harpoon"] = "rbxassetid://2690396999", ["Egg Cannon"] = "rbxassetid://6568169777", ["Epic Chest"] = "rbxassetid://4717828261",
            ["FabricBlock"] = "rbxassetid://1608274294", ["Firework"] = "rbxassetid://2042685042", ["FireworkA"] = "rbxassetid://7036591081",
            ["FireworkB"] = "rbxassetid://7036612976", ["FireworkC"] = "rbxassetid://7036613636", ["FireworkD"] = "rbxassetid://7036614604",
            ["Flag"] = "rbxassetid://845563550", ["FrontWheel"] = "rbxassetid://4736855340", ["FrontWheelCookie"] = "rbxassetid://4803870316",
            ["FrontWheelMint"] = "rbxassetid://6228838828", ["Gameboard"] = "rbxassetid://3162472457", ["Gate"] = "rbxassetid://81337112926102",
            ["GlassBlock"] = "rbxassetid://1335289047", ["Glue"] = "rbxassetid://1887147909", ["Gold Block"] = "rbxassetid://1678364253",
            ["Golden Harpoon"] = "rbxassetid://3583968049", ["GrassBlock"] = "rbxassetid://2417963634", ["GunMount"] = "rbxassetid://7130971085",
            ["HalloweenThruster"] = "rbxassetid://2501530509", ["Harpoon"] = "rbxassetid://2062877865", ["Heart"] = "rbxassetid://2855511869",
            ["Helm"] = "rbxassetid://845567402", ["HingeBlocks"] = "rbxassetid://3162470626", ["Huge Wheels Pack"] = "rbxassetid://5452788883",
            ["HugeBackWheel"] = "rbxassetid://4742770672", ["HugeFrontWheel"] = "rbxassetid://4742773097", ["HugeMotor"] = "rbxassetid://1865438463",
            ["IceBlock"] = "rbxassetid://1608273971", ["JackOLantern"] = "rbxassetid://4079113414", ["JetPackEaster"] = "rbxassetid://3230273718",
            ["JetPackStar"] = "rbxassetid://3268106680", ["JetPackSteampunk"] = "rbxassetid://3838566130", ["JetPacks"] = "rbxassetid://3230273281",
            ["JetTurbine"] = "rbxassetid://2592852037", ["JetTurbineWinter"] = "rbxassetid://2690396507", ["KnightSwordMount"] = "rbxassetid://7131029546",
            ["Lamp"] = "rbxassetid://2413603467", ["LaserTurret"] = "rbxassetid://12229204385", ["Legacy Car Pack"] = "rbxassetid://9236142098",
            ["Legendary Chest"] = "rbxassetid://4717828937", ["Lever"] = "rbxassetid://1608273289", ["LifePreserver"] = "rbxassetid://958894042",
            ["LightBulb"] = "rbxassetid://6635725107", ["LightningStaffMount"] = "rbxassetid://7131031163", ["Locked Doors"] = "rbxassetid://3162472006",
            ["Magnets"] = "rbxassetid://2910074282", ["MarbleBlock"] = "rbxassetid://845566206", ["MarbleRod"] = "rbxassetid://845564866",
            ["Mast"] = "rbxassetid://845566917", ["MegaThruster"] = "rbxassetid://1358894694", ["MetalBlock"] = "rbxassetid://845565844",
            ["MetalRod"] = "rbxassetid://845564481", ["MiniGun"] = "rbxassetid://2302342262", ["Mint Wheels Pack"] = "rbxassetid://15870902863",
            ["Motor"] = "rbxassetid://9236142098", ["MysteryBox"] = "rbxassetid://2035087825", ["Neon Block"] = "rbxassetid://2690438936",
            ["Note"] = "rbxassetid://8452606673", ["ObsidianBlock"] = "rbxassetid://1335288552", ["Parachutes"] = "rbxassetid://6635488100",
            ["PilotSeat"] = "rbxassetid://2592852717", ["PineTree"] = "rbxassetid://4210890467", ["Pistons"] = "rbxassetid://3162469425",
            ["Plane Parts"] = "rbxassetid://2592852037", ["PlasticBlock"] = "rbxassetid://1609332225", ["Plushie 1"] = "rbxassetid://2223411329",
            ["Plushie 2"] = "rbxassetid://2214257779", ["Plushie 3"] = "rbxassetid://3591541892", ["Plushie 4"] = "rbxassetid://4918988544",
            ["Portal"] = "rbxassetid://3744399826", ["Potions"] = "rbxassetid://3500449318", ["Pumpkin"] = "rbxassetid://1105248393",
            ["Rare Chest"] = "rbxassetid://4717827311", ["RemoteController"] = "rbxassetid://136054636161416", ["Rope"] = "rbxassetid://16088186920",
            ["RustedBlock"] = "rbxassetid://845565648", ["RustedRod"] = "rbxassetid://845564347", ["SandBlock"] = "rbxassetid://2418018500",
            ["Seat"] = "rbxassetid://845567578", ["SensorBlock"] = "rbxassetid://132227816468395", ["Servo"] = "rbxassetid://1863050474",
            ["Shield Generators"] = "rbxassetid://3162472660", ["Sign"] = "rbxassetid://4539749166", ["SmoothWoodBlock"] = "rbxassetid://8142306398",
            ["SnowballTurret"] = "rbxassetid://8452611946", ["Soccer Ball"] = "rbxassetid://2732318916", ["Sonic Jet Turbine"] = "rbxassetid://2592851747",
            ["SpikeTrap"] = "rbxassetid://7207314809", ["Spring"] = "rbxassetid://1863049770", ["Star"] = "rbxassetid://1916677740",
            ["Steel I-Beam"] = "rbxassetid://845566665", ["Step"] = "rbxassetid://845568429", ["SticksOfTNT"] = "rbxassetid://2511283148",
            ["StoneBlock"] = "rbxassetid://845565497", ["StoneRod"] = "rbxassetid://845564162", ["Switch"] = "rbxassetid://6361970614",
            ["SwitchBig"] = "rbxassetid://6828907824", ["SwordMount"] = "rbxassetid://7130969623", ["TNT"] = "rbxassetid://932196135",
            ["Throne"] = "rbxassetid://845567243", ["Thruster"] = "rbxassetid://1317812037", ["TitaniumBlock"] = "rbxassetid://845566458",
            ["TitaniumRod"] = "rbxassetid://845565080", ["Torch"] = "rbxassetid://5717267458", ["ToyBlock"] = "rbxassetid://5578285243",
            ["TreasureLarge"] = "rbxassetid://5176249676", ["TreasureMedium"] = "rbxassetid://5176250512", ["TreasureSmall"] = "rbxassetid://5176251125",
            ["Trophy 1st"] = "rbxassetid://5299317467", ["Trophy 2nd"] = "rbxassetid://5299318083", ["Trophy 3rd"] = "rbxassetid://5299319293",
            ["Trophy Master"] = "rbxassetid://6876313983", ["Truss"] = "rbxassetid://845568199", ["Ultra Boat Motor"] = "rbxassetid://4539748713",
            ["Ultra Jetpack"] = "rbxassetid://3268107303", ["Ultra Thruster"] = "rbxassetid://3164908588", ["Uncommon Chest"] = "rbxassetid://4717826702",
            ["Wedge"] = "rbxassetid://845568062", ["Window"] = "rbxassetid://845563704", ["WinterThruster"] = "rbxassetid://1298650848",
            ["WoodBlock"] = "rbxassetid://845568340", ["WoodDoor"] = "rbxassetid://1191997076", ["WoodRod"] = "rbxassetid://845563975",
            ["WoodTrapDoor"] = "rbxassetid://1191997319", ["YellowChest"] = "rbxassetid://976448763",
        }

        -- 宽松键：去掉 block / 复数 s、es 后再比，
        -- 用来对上 "BalloonBlock" ↔ "Balloons"、"LockedDoor" ↔ "Locked Doors" 这类差异
        local function looseKey(name)
            local k = keyOf(name)
            k = k:gsub("es$", "")     -- boxes → box
            k = k:gsub("s$", "")      -- balloons → balloon / hingeBlocks 的 s
            k = k:gsub("block$", "")  -- balloonBlock → balloon
            return k
        end

        local BLOCK_ICON_BY_KEY = {}
        local BLOCK_ICON_LOOSE = {}
        for nm, url in pairs(BLOCK_ICON_URLS) do
            BLOCK_ICON_BY_KEY[keyOf(nm)] = url
            BLOCK_ICON_LOOSE[looseKey(nm)] = url
        end

        local CODE_BY_KEY = {}
        for i = 1, #BLOCK_CODES do
            local code = BLOCK_CODES[i]
            CODE_BY_KEY[keyOf(code)] = code
        end

        -- 中文别名：本机目录凑不上时用来搭桥（同样先过 keyOf）
        local NAME_ALIAS = {
            ["金币"] = "Gold",
            ["楔"] = "Wedge",
            ["角楔"] = "CornerWedge",
            ["弹簧"] = "Spring",
            ["加农炮"] = "Cannon",
            ["活塞"] = "Piston",
            ["胶水"] = "Glue",
            ["铰链"] = "Hinge",
            ["马达"] = "Motor",
            ["电机"] = "Motor",
            ["灯泡"] = "LightBulb",
            ["尖刺陷阱"] = "SpikeTrap",
            ["木块"] = "WoodBlock",
            ["石块"] = "StoneBlock",
            ["玻璃块"] = "GlassBlock",
            ["金属块"] = "MetalBlock",
            ["塑料块"] = "PlasticBlock",
            ["砖块"] = "BrickBlock",
            ["沙块"] = "SandBlock",
            ["冰块"] = "IceBlock",
            ["黑曜石块"] = "ObsidianBlock",
            ["钛块"] = "TitaniumBlock",
            ["混凝土块"] = "ConcreteBlock",
            ["绳子"] = "Rope",
            ["木杆"] = "WoodRod",
            ["石杆"] = "StoneRod",
            ["金属杆"] = "MetalRod",
            ["舵"] = "Helm",
            ["椅子"] = "Seat",
            ["火把"] = "Torch",
            ["磁铁"] = "Magnet",
            ["推进器"] = "Thruster",
        }

        local ALIAS_BY_KEY = {}
        for zh, code in pairs(NAME_ALIAS) do
            ALIAS_BY_KEY[keyOf(zh)] = code
        end

        -- 货币键（不是方块，单独按"金币"显示）
        local GOLD_KEYS = {
            gold = true,
            golds = true,
            goldvalue = true,
            money = true,
            coins = true,
            ["金币"] = true,
            ["金币数"] = true,
        }

        local function isCJK(s)
            return string.find(s, "[\128-\255]") ~= nil
        end

        -- 目录里的 asset 可以是纯 id、数字或已经是 rbxassetid://，
        -- 统一成 ImageLabel 能直接吃的形式
        local function iconOf(asset)
            if asset == nil then
                return nil
            end
            if type(asset) == "table" then
                -- 有些目录把图存成 { id = ... } / { assetId = ... }
                return iconOf(asset.id or asset.assetId or asset.imageId or asset.Image or asset.Url)
            end
            if type(asset) == "number" then
                if asset <= 0 then
                    return nil
                end
                -- 纯数字多半是贴花/资源 id，走缩略图接口最稳
                return string.format("rbxthumb://type=Asset&id=%d&w=150&h=150", math.floor(asset))
            end
            local str = tostring(asset)
            if str == "" then
                return nil
            end
            if string.find(str, "://", 1, true) then
                return str
            end
            if string.match(str, "^%d+$") then
                return string.format("rbxthumb://type=Asset&id=%s&w=150&h=150", str)
            end
            return "rbxassetid://" .. str
        end

        -- 目录条目的图片字段各家命名不一，按可能性依次找
        local ICON_FIELDS = {
            "asset", "assetId", "image", "imageId", "icon", "img",
            "thumbnail", "preview", "decal", "texture", "mesh",
        }

        -- 值像不像图片地址（rbxassetid://… 或 6 位以上纯数字）。
        -- 价格/数量这类字段必须排除，否则会把 price 当成资源 id 画出破图。
        local ICON_SKIP_KEYS = {
            price = true, unit = true, quantity = true, robux = true, pricerobux = true,
            stock = true, count = true, order = true, index = true, tier = true,
        }

        local function looksLikeAsset(v)
            if type(v) == "number" then
                return v >= 1000000
            end
            if type(v) ~= "string" then
                return false
            end
            if string.find(v, "rbxassetid://", 1, true) then
                return true
            end
            return string.match(v, "^%d%d%d%d%d%d+$") ~= nil
        end

        local function pickIcon(entry)
            if type(entry) ~= "table" then
                return nil
            end
            -- 先按常见字段名找
            for i = 1, #ICON_FIELDS do
                local url = iconOf(entry[ICON_FIELDS[i]])
                if url then
                    return url
                end
            end
            -- 再兜底：字段名不认识也没关系，扫一遍看谁像图片地址
            for k, v in pairs(entry) do
                if type(k) == "string" and not ICON_SKIP_KEYS[string.lower(k)]
                    and looksLikeAsset(v) then
                    local url = iconOf(v)
                    if url then
                        return url
                    end
                end
            end
            return nil
        end

        -- 取名字前 1~2 个字符做色块文字（中文取 1 个字，英文取 2 个字母）
        local function initialOf(name)
            local str = tostring(name or "?")
            if str == "" then
                return "?"
            end
            local b = string.byte(str, 1) or 0
            if b >= 224 then
                return string.sub(str, 1, 3)
            elseif b >= 192 then
                return string.sub(str, 1, 2)
            end
            return string.upper(string.sub(str, 1, 2))
        end

        -- 用名字散列出一个稳定的色相，同一方块每次颜色一致
        local function badgeColor(name)
            local h = 0
            local str = tostring(name or "")
            for i = 1, #str do
                h = (h * 31 + string.byte(str, i)) % 360
            end
            return Color3.fromHSV(h / 360, 0.45, 0.60)
        end

        -- 取图标：目录条目 → 内置表精确名 → 内置表宽松名（去 block/复数）
        local function iconFor(code, label, entry)
            local url = pickIcon(entry)
            if url then
                return url
            end
            local hit = BLOCK_ICON_BY_KEY[keyOf(label)] or BLOCK_ICON_BY_KEY[keyOf(code)]
            if hit then
                return hit
            end
            hit = BLOCK_ICON_LOOSE[looseKey(label)] or BLOCK_ICON_LOOSE[looseKey(code)]
            if hit then
                return hit
            end
            return nil
        end

        -- 变量名 → 目录正名（兜底路径用；目录可用时以目录 label 为准）
        local function canonicalName(raw)
            local name = tostring(raw or "")
            if name == "" then
                return name
            end
            local k = keyOf(name)
            local hit = ALIAS_BY_KEY[k] or CODE_BY_KEY[k]
            if hit then
                return hit
            end
            return name
        end


        mod.api = {
            -- 自己也要在列表里（方便看自己的存档/资料），排在最前面
            list = function()
                local out, me = {}, nil
                for _, plr in ipairs(Players:GetPlayers()) do
                    if plr == LocalPlayer then
                        me = plr
                    else
                        out[#out + 1] = plr
                    end
                end
                table.sort(out, function(a, b)
                    return tostring(a.Name) < tostring(b.Name)
                end)
                if me then
                    table.insert(out, 1, me)
                end
                return out
            end,

            isSelf = function(plr)
                return plr == LocalPlayer
            end,

            -- 列表显示用的名字：用户名（显示名）
            label = function(plr)
                return Util.playerLabel(plr)
            end,

            ["goto"] = function(plr)
                if plr == LocalPlayer then
                    Notify.push("这是你自己", "info")
                    return false
                end
                local hrp = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
                local mine = Util.getHRP()
                if hrp and mine then
                    mine.CFrame = hrp.CFrame * CFrame.new(0, 0, 3)
                    Notify.push("已靠近 " .. plr.Name, "info")
                    return true
                end
                Notify.push("目标不可用", "warning")
                return false
            end,

            copyName = function(plr)
                safe(function()
                    if setclipboard then
                        setclipboard(plr.Name)
                        Notify.push("已复制：" .. plr.Name, "success")
                    end
                end)
            end,

            -- 读对方存档：完全照参考脚本的路子（ReSwift 44567）——只认游戏自己的方块目录。
            -- 目录里有的才算道具，名字取目录的 label；目录外的（锁定工具、绘画工具…）
            -- 一律不计入，只记个数量。这样列表里不会混进工具，也不会中英乱名。
            profile = function(plr)
                local out = {
                    fields = {},
                    blockFields = {},
                    otherFields = {},
                    workspaceGroups = {},
                    unresolved = {},
                    ignoredNames = {},
                    saves = {},
                    blocks = 0,
                    blockTotal = 0,
                    merged = 0,
                    ignored = 0,
                    gold = nil,
                    source = "builtin",
                    hasData = false,
                    name = "",
                }
                if not plr then
                    return out
                end
                out.name = tostring(plr.Name)

                -- 先把 Data 的数值收成「归一化键 → 数量」，同名多份直接相加
                local vals, rawByKey = {}, {}
                local data
                pcall(function()
                    data = plr:FindFirstChild("Data")
                end)
                if data then
                    out.hasData = true
                    local ok, kids = pcall(function()
                        return data:GetChildren()
                    end)
                    if ok and kids then
                        for i = 1, #kids do
                            local ch = kids[i]
                            local v
                            pcall(function()
                                v = ch.Value
                            end)
                            if type(v) == "number" then
                                local raw = tostring(ch.Name)
                                local k = keyOf(raw)
                                if k ~= "" then
                                    if vals[k] == nil then
                                        rawByKey[k] = raw
                                        vals[k] = v
                                    else
                                        vals[k] = vals[k] + v
                                        out.merged = out.merged + 1
                                    end
                                end
                            end
                        end
                    end
                end

                -- 存档里除了数量，还有"保存的构建"的名字（字符串值）。
                -- 这些名字就是玩家在游戏「保存」界面里看到的那一串，别人也能读到。
                if data then
                    local seenSave = {}
                    local function collectSaves(container, depth)
                        local ok, kids = pcall(function()
                            return container:GetChildren()
                        end)
                        if not ok or not kids then
                            return
                        end
                        for i = 1, #kids do
                            local ch = kids[i]
                            local v, got = nil, false
                            pcall(function()
                                v = ch.Value
                                got = true
                            end)
                            if got and v ~= nil then
                                if type(v) == "string" and v ~= "" and not seenSave[v] then
                                    seenSave[v] = true
                                    out.saves[#out.saves + 1] = {
                                        name = v,
                                        slot = tostring(ch.Name),
                                    }
                                end
                            elseif depth < 1 then
                                -- 值对象之外的容器（Data/Saves 之类的子文件夹）再往里看一层
                                collectSaves(ch, depth + 1)
                            end
                        end
                    end
                    collectSaves(data, 0)
                    if #out.saves == 0 then
                        -- 有些版本把保存槽挂在玩家身上（Saves/SaveSlots 之类），
                        -- Data 里找不到就再扫一层玩家直属容器
                        local okp, kids = pcall(function()
                            return plr:GetChildren()
                        end)
                        if okp and kids then
                            for i = 1, #kids do
                                local ch = kids[i]
                                if ch ~= data and ch ~= plr.Character then
                                    collectSaves(ch, 1)
                                    if #out.saves > 0 then
                                        break
                                    end
                                end
                            end
                        end
                    end
                end

                local cat = getCatalog()
                local unknown = {}
                local seenBlock, seenOther = {}, {}

                local function addBlock(name, code, family, v, raw, worth, asset)
                    local key = "b:" .. name
                    local slot = seenBlock[key]
                    if slot then
                        slot.value = slot.value + v
                        if worth then
                            slot.worth = (slot.worth or 0) + worth
                        end
                        out.merged = out.merged + 1
                        return
                    end
                    slot = {
                        name = name,
                        code = code,
                        family = family or "",
                        value = v,
                        worth = worth,
                        asset = asset,
                        raw = raw or name,
                    }
                    seenBlock[key] = slot
                    out.blockFields[#out.blockFields + 1] = slot
                end

                if cat then
                    out.source = "catalog"
                    -- 目录索引：code 与 label 都指向同一个 code
                    local byKey = {}
                    for i = 1, #cat.order do
                        local code = tostring(cat.order[i])
                        byKey[keyOf(code)] = code
                        local info = cat.blocks[code]
                        if info and info.label then
                            byKey[keyOf(info.label)] = code
                        end
                    end

                    for k, v in pairs(vals) do
                        if v ~= 0 then
                            local code = byKey[k]
                            if not code then
                                local alias = ALIAS_BY_KEY[k]
                                if alias then
                                    code = byKey[keyOf(alias)]
                                end
                            end
                            if code then
                                local info = cat.blocks[code]
                                local label = (info and info.label) and tostring(info.label) or code
                                local worth
                                if cat.valueOf then
                                    local okv, got = pcall(cat.valueOf, code, v)
                                    if okv and type(got) == "number" then
                                        worth = got
                                    end
                                end
                                addBlock(label, code, info and info.family, v, rawByKey[k], worth,
                                    iconFor(code, label, info))
                            elseif GOLD_KEYS[k] then
                                out.gold = (out.gold or 0) + v
                            else
                                out.ignored = out.ignored + 1
                                if #out.ignoredNames < 12 then
                                    out.ignoredNames[#out.ignoredNames + 1] = rawByKey[k] or "?"
                                end
                            end
                        end
                    end
                else
                    -- 目录拿不到（执行器/版本差异）：退回内置名字表，
                    -- 并额外把"名字带工具"的开关类条目剔掉，避免又变成工具列表
                    out.source = "builtin"
                    for k, v in pairs(vals) do
                        if v ~= 0 then
                            local raw = rawByKey[k] or k
                            local name = canonicalName(raw)
                            local isBlock = CODE_BY_KEY[k] ~= nil
                                or CODE_BY_KEY[keyOf(name)] ~= nil
                                or string.find(string.lower(raw), "block", 1, true) ~= nil
                                or string.find(string.lower(name), "block", 1, true) ~= nil
                            if GOLD_KEYS[k] then
                                out.gold = (out.gold or 0) + v
                            elseif isBlock then
                                addBlock(name, name, "", v, raw, nil,
                                    BLOCK_ICON_BY_KEY[keyOf(name)] or BLOCK_ICON_LOOSE[looseKey(name)])
                            elseif string.find(raw, "工具", 1, true) or string.find(raw, "Tool", 1, true) then
                                out.ignored = out.ignored + 1
                                if #out.ignoredNames < 12 then
                                    out.ignoredNames[#out.ignoredNames + 1] = raw
                                end
                            else
                                local key = "o:" .. name
                                local slot = seenOther[key]
                                if slot then
                                    slot.value = slot.value + v
                                    out.merged = out.merged + 1
                                else
                                    slot = { name = name, raw = raw, value = v }
                                    seenOther[key] = slot
                                    unknown[#unknown + 1] = slot
                                    if name == raw and isCJK(raw) and #out.unresolved < 60 then
                                        out.unresolved[#out.unresolved + 1] = raw
                                    end
                                end
                            end
                        end
                    end
                end

                local function byValue(a, b)
                    if a.value == b.value then
                        return a.name < b.name
                    end
                    return a.value > b.value
                end
                table.sort(out.blockFields, byValue)
                out.iconCount = 0
                for i = 1, #out.blockFields do
                    if out.blockFields[i].asset then
                        out.iconCount = out.iconCount + 1
                    end
                    out.blockTotal = out.blockTotal + out.blockFields[i].value
                    out.valueTotal = (out.valueTotal or 0) + (out.blockFields[i].worth or 0)
                end
                if out.valueTotal == 0 then
                    out.valueTotal = nil
                end

                -- 工作区里这个玩家的方块：总数 + 按名字归类（不依赖存档）
                local blocks
                pcall(function()
                    blocks = workspace:FindFirstChild("Blocks")
                end)
                local folder = blocks and blocks:FindFirstChild(plr.Name)
                if folder then
                    local ok, kids = pcall(function()
                        return folder:GetChildren()
                    end)
                    if ok and kids then
                        local map = {}
                        for i = 1, #kids do
                            local ch = kids[i]
                            local isBlock = false
                            pcall(function()
                                isBlock = ch:IsA("Model") or ch:IsA("BasePart")
                            end)
                            if isBlock then
                                out.blocks = out.blocks + 1
                                local nm = canonicalName(ch.Name)
                                map[nm] = (map[nm] or 0) + 1
                            end
                        end
                        for nm, cnt in pairs(map) do
                            out.workspaceGroups[#out.workspaceGroups + 1] = { name = nm, value = cnt }
                        end
                        table.sort(out.workspaceGroups, function(a, b)
                            if a.value == b.value then
                                return a.name < b.name
                            end
                            return a.value > b.value
                        end)
                    end
                end

                -- 存档栏：不再罗列数据键，而是给一份"他存档里有什么"的汇总
                local function addRow(name, value, note)
                    out.otherFields[#out.otherFields + 1] = { name = name, value = value, note = note }
                end
                if out.gold then
                    addRow("金币", out.gold)
                end
                addRow("方块种类", #out.blockFields)
                addRow("方块合计", out.blockTotal)
                if out.valueTotal then
                    addRow("总价值", math.floor(out.valueTotal + 0.5))
                end
                addRow("场上方块", out.blocks)
                for i = 1, #unknown do
                    out.otherFields[#out.otherFields + 1] = unknown[i]
                end

                for i = 1, #out.blockFields do
                    out.fields[#out.fields + 1] = out.blockFields[i]
                end
                for i = 1, #out.otherFields do
                    out.fields[#out.fields + 1] = out.otherFields[i]
                end
                return out
            end,

            -- 变量名 → 正名（兜底路径与测试用）
            canonical = function(raw)
                return canonicalName(raw)
            end,

            -- 目录是否可用 / 收录多少条
            hasCatalog = function()
                return getCatalog() ~= nil
            end,
            catalogSize = function()
                local cat = getCatalog()
                if cat then
                    return #cat.order
                end
                return #BLOCK_CODES
            end,
        }


        -- ------------------------------------------------------------ 资料二级界面
        -- 版式：抬头 → 内容（方块库存 | 存档数据 两张独立卡片）→ 页脚。
        -- 两张卡片各自带标题、统计、搜索、零值开关和独立滚动区，互不干扰。
        -- 窗口尺寸按视口计算；宽度不足时从「左右双栏」自动切成「分页签」，
        -- 保证任何分辨率下都只有一张紧凑列表在滚动。
        local profileGui
        local vpConn
        local HEAD_H, FOOT_H, PAD, GAP = 64, 54, 12, 10
        local TAB_H = 38

        local function closeProfile()
            if vpConn then
                pcall(function()
                    vpConn:Disconnect()
                end)
                vpConn = nil
            end
            if profileGui then
                pcall(function()
                    profileGui:Destroy()
                end)
                profileGui = nil
            end
        end

        local function fmtInt(n)
            local neg = n < 0
            local str = tostring(math.floor(math.abs(n) + 0.5))
            local out, count = "", 0
            for i = #str, 1, -1 do
                out = string.sub(str, i, i) .. out
                count = count + 1
                if count % 3 == 0 and i > 1 then
                    out = "," .. out
                end
            end
            return (neg and "-" or "") .. out
        end

        local function viewportSize()
            local w, h = 1280, 720
            pcall(function()
                local cam = workspace.CurrentCamera
                if cam and cam.ViewportSize then
                    w = tonumber(cam.ViewportSize.X) or w
                    h = tonumber(cam.ViewportSize.Y) or h
                end
            end)
            if not w or w <= 0 then
                w = 1280
            end
            if not h or h <= 0 then
                h = 720
            end
            return w, h
        end

        -- 一张卡片：色条 + 标题 + 统计 + 复制 / 搜索 + 零值开关 / 独立滚动列表
        local function makePane(parent, cfg)
            local pane = inst("Frame", {
                Name = cfg.name,
                BackgroundColor3 = Palette.sunken,
                BorderSizePixel = 0,
                ClipsDescendants = true,
                ZIndex = 3,
            }, parent)
            corner(pane, 10)
            stroke(pane, WHITE, 0.88)

            local bar = inst("Frame", {
                Size = UDim2.new(0, 3, 0, 14),
                Position = UDim2.new(0, 10, 0, 10),
                BackgroundColor3 = cfg.accent,
                BorderSizePixel = 0,
                ZIndex = 4,
            }, pane)
            corner(bar, 2)

            inst("TextLabel", {
                Size = UDim2.new(1, -104, 0, 18),
                Position = UDim2.new(0, 21, 0, 6),
                BackgroundTransparency = 1,
                Font = Enum.Font.GothamBold,
                TextSize = 13,
                TextColor3 = Palette.text,
                TextXAlignment = Enum.TextXAlignment.Left,
                TextTruncate = Enum.TextTruncate.AtEnd,
                Text = cfg.title,
                ZIndex = 4,
            }, pane)

            local stat = inst("TextLabel", {
                Name = "Stat",
                Size = UDim2.new(1, -104, 0, 14),
                Position = UDim2.new(0, 21, 0, 24),
                BackgroundTransparency = 1,
                Font = Enum.Font.Gotham,
                TextSize = 10,
                TextColor3 = Palette.text3,
                TextXAlignment = Enum.TextXAlignment.Left,
                TextTruncate = Enum.TextTruncate.AtEnd,
                Text = cfg.stat or "",
                ZIndex = 4,
            }, pane)

            local copyBtn = inst("TextButton", {
                Name = "CopyPane",
                Size = UDim2.new(0, 46, 0, 22),
                Position = UDim2.new(1, -54, 0, 9),
                BackgroundColor3 = Palette.raised,
                Text = "复制",
                Font = Enum.Font.Gotham,
                TextSize = 10,
                TextColor3 = Palette.text2,
                AutoButtonColor = false,
                BorderSizePixel = 0,
                ZIndex = 5,
            }, pane)
            corner(copyBtn, 6)

            local search = inst("TextBox", {
                Name = "Search",
                Position = UDim2.new(0, 8, 0, 44),
                Size = UDim2.new(1, -104, 0, 26),
                BackgroundColor3 = Palette.bg,
                BorderSizePixel = 0,
                Font = Enum.Font.Gotham,
                TextSize = 11,
                TextColor3 = Palette.text,
                TextXAlignment = Enum.TextXAlignment.Left,
                PlaceholderText = "搜索名称…",
                PlaceholderColor3 = Palette.text3,
                Text = "",
                ClearTextOnFocus = false,
                ZIndex = 5,
            }, pane)
            corner(search, 6)
            inst("UIPadding", {
                PaddingLeft = UDim.new(0, 8),
                PaddingRight = UDim.new(0, 8),
            }, search)

            local toggle = inst("TextButton", {
                Name = "ToggleZero",
                Size = UDim2.new(0, 88, 0, 26),
                Position = UDim2.new(1, -96, 0, 44),
                BackgroundColor3 = Palette.raised,
                Text = "○ 隐藏 0 值",
                Font = Enum.Font.Gotham,
                TextSize = 10,
                TextColor3 = Palette.text2,
                AutoButtonColor = false,
                BorderSizePixel = 0,
                ZIndex = 5,
            }, pane)
            corner(toggle, 6)

            local list = inst("ScrollingFrame", {
                Name = "List",
                Position = UDim2.new(0, 6, 0, 78),
                Size = UDim2.new(1, -12, 1, -86),
                BackgroundTransparency = 1,
                BorderSizePixel = 0,
                ScrollBarThickness = 3,
                CanvasSize = UDim2.new(0, 0, 0, 0),
                ZIndex = 4,
            }, pane)
            pcall(function()
                list.ScrollingDirection = Enum.ScrollingDirection.Y
                list.ScrollBarImageColor3 = Palette.text3
            end)

            local hint = inst("TextLabel", {
                Name = "Hint",
                Position = UDim2.new(0, 14, 0, 84),
                Size = UDim2.new(1, -28, 0, 64),
                BackgroundTransparency = 1,
                Font = Enum.Font.Gotham,
                TextSize = 11,
                TextColor3 = Palette.text3,
                TextWrapped = true,
                TextXAlignment = Enum.TextXAlignment.Left,
                TextYAlignment = Enum.TextYAlignment.Top,
                Visible = false,
                Text = "",
                ZIndex = 6,
            }, pane)

            local state = { items = {}, search = "", hideZero = true, emptyText = cfg.emptyText or "没有数据" }
            local setStat, setItems, refreshToggle, render

            function refreshToggle()
                if state.hideZero then
                    toggle.Text = "● 隐藏 0 值"
                    toggle.TextColor3 = Palette.text
                    toggle.BackgroundColor3 = Palette.accent
                else
                    toggle.Text = "○ 隐藏 0 值"
                    toggle.TextColor3 = Palette.text2
                    toggle.BackgroundColor3 = Palette.raised
                end
            end

            function render()
                -- 先拷一份再销毁：GetChildren 在部分实现里返回的是内部数组，
                -- 边遍历边删除会漏项（Roblox 上是新表，但这样写两边都稳）
                local doomed, n = {}, 0
                local kids = list:GetChildren()
                for i = 1, #kids do
                    local ch = kids[i]
                    if ch and ch:IsA("Frame") then
                        n = n + 1
                        doomed[n] = ch
                    end
                end
                for i = 1, n do
                    pcall(function()
                        doomed[i]:Destroy()
                    end)
                end

                local q = string.lower(tostring(state.search or ""))
                -- 全是 0 时不要隐藏任何东西：那种情况下列表会变空白，看起来像坏了。
                -- （实测有些玩家/服务器下发的存档数值恒为 0，此时应当照常显示）
                local nonzeroTotal = 0
                for i = 1, #state.items do
                    if (tonumber(state.items[i].value) or 0) ~= 0 then
                        nonzeroTotal = nonzeroTotal + 1
                    end
                end
                local hide = state.hideZero and nonzeroTotal > 0

                local shown, hidden, matched = 0, 0, 0
                for i = 1, #state.items do
                    local it = state.items[i]
                    local zero = ((tonumber(it.value) or 0) == 0)
                    local passSearch = (q == "") or string.find(string.lower(it.name), q, 1, true) ~= nil
                    if passSearch then
                        matched = matched + 1
                        if hide and zero then
                            hidden = hidden + 1
                        else
                            shown = shown + 1
                            if shown <= 400 then
                                local row = inst("Frame", {
                                    Size = UDim2.new(1, -8, 0, 24),
                                    Position = UDim2.new(0, 4, 0, (shown - 1) * 27),
                                    BackgroundColor3 = Palette.raised,
                                    BackgroundTransparency = (shown % 2 == 0) and 0.55 or 1,
                                    BorderSizePixel = 0,
                                    ZIndex = 5,
                                }, list)

                                -- 图标位始终占住：有图片就画图片，没有就画首字母色块，
                                -- 这样每行都有对应标记，且文字始终对齐
                                local icon = iconOf(it.asset)
                                local nameX, nameW = 30, -114
                                if not icon then
                                    local badge = inst("Frame", {
                                        Name = "Badge",
                                        Size = UDim2.new(0, 18, 0, 18),
                                        Position = UDim2.new(0, 7, 0, 3),
                                        BackgroundColor3 = badgeColor(it.name),
                                        BackgroundTransparency = zero and 0.6 or 0.15,
                                        BorderSizePixel = 0,
                                        ZIndex = 6,
                                    }, row)
                                    corner(badge, 4)
                                    inst("TextLabel", {
                                        Name = "BadgeText",
                                        Size = UDim2.new(1, 0, 1, 0),
                                        BackgroundTransparency = 1,
                                        Font = Enum.Font.GothamBold,
                                        TextSize = 9,
                                        TextColor3 = Palette.text,
                                        Text = initialOf(it.name),
                                        ZIndex = 7,
                                    }, badge)
                                end
                                if icon then
                                    local img = inst("ImageLabel", {
                                        Name = "Icon",
                                        Size = UDim2.new(0, 18, 0, 18),
                                        Position = UDim2.new(0, 7, 0, 3),
                                        BackgroundTransparency = 1,
                                        BorderSizePixel = 0,
                                        Image = icon,
                                        ImageTransparency = zero and 0.55 or 0,
                                        ZIndex = 6,
                                    }, row)
                                    pcall(function()
                                        img.ScaleType = Enum.ScaleType.Fit
                                    end)
                                end

                                inst("TextLabel", {
                                    Name = "Name",
                                    Size = UDim2.new(1, nameW, 1, 0),
                                    Position = UDim2.new(0, nameX, 0, 0),
                                    BackgroundTransparency = 1,
                                    Font = Enum.Font.Gotham,
                                    TextSize = 11,
                                    TextColor3 = zero and Palette.text3 or Palette.text,
                                    TextXAlignment = Enum.TextXAlignment.Left,
                                    TextTruncate = Enum.TextTruncate.AtEnd,
                                    Text = tostring(it.name),
                                    ZIndex = 6,
                                }, row)

                                inst("TextLabel", {
                                    Size = UDim2.new(0, 76, 1, 0),
                                    Position = UDim2.new(1, -84, 0, 0),
                                    BackgroundTransparency = 1,
                                    Font = Enum.Font.GothamBold,
                                    TextSize = 11,
                                    TextColor3 = zero and Palette.text3 or cfg.accent,
                                    TextXAlignment = Enum.TextXAlignment.Right,
                                    TextTruncate = Enum.TextTruncate.AtEnd,
                                    Text = it.text or fmtInt(it.value),
                                    ZIndex = 6,
                                }, row)
                            end
                        end
                    end
                end

                list.CanvasSize = UDim2.new(0, 0, 0, math.max(1, math.min(shown, 400)) * 27 + 6)

                if shown > 0 then
                    hint.Visible = false
                else
                    hint.Visible = true
                    if #state.items == 0 then
                        hint.Text = state.emptyText
                    elseif matched == 0 then
                        hint.Text = "没有匹配「" .. tostring(state.search) .. "」的字段"
                    elseif hidden > 0 then
                        hint.Text = string.format("有 %d 项全是 0，已隐藏。点右侧「○ 隐藏 0 值」可显示。", hidden)
                    else
                        hint.Text = state.emptyText
                    end
                end
            end

            function setStat(text)
                stat.Text = tostring(text or "")
            end

            function setItems(items, emptyText)
                state.items = items or {}
                if emptyText then
                    state.emptyText = emptyText
                end
                render()
            end

            search:GetPropertyChangedSignal("Text"):Connect(function()
                state.search = tostring(search.Text or "")
                render()
            end)

            toggle.MouseButton1Click:Connect(function()
                state.hideZero = not state.hideZero
                refreshToggle()
                render()
            end)

            copyBtn.MouseButton1Click:Connect(function()
                if cfg.onCopy then
                    safe(cfg.onCopy)
                end
            end)

            refreshToggle()
            render()

            return {
                frame = pane,
                setItems = setItems,
                setStat = setStat,
                state = state,
                list = list,
            }
        end

        local function openProfile(plr)
            closeProfile()
            if not plr then
                return
            end
            local info = mod.api.profile(plr)
            local pg = LocalPlayer:FindFirstChild("PlayerGui")
            if not pg then
                return
            end

            local gui = inst("ScreenGui", {
                Name = "OnyxProfile",
                ResetOnSpawn = false,
                IgnoreGuiInset = true,
                DisplayOrder = 10000,
            }, pg)
            profileGui = gui
            pcall(function()
                gui:SetAttribute("Onyx", true)
            end)

            -- 遮罩：挡住主界面点击，点一下也能关
            local dim = inst("Frame", {
                Name = "Dim",
                Size = UDim2.new(1, 0, 1, 0),
                BackgroundColor3 = BLACK,
                BackgroundTransparency = 0.5,
                BorderSizePixel = 0,
                Active = true,
                ZIndex = 1,
            }, gui)
            pcall(function()
                dim.InputBegan:Connect(function(input)
                    if input and input.UserInputType == Enum.UserInputType.MouseButton1 then
                        closeProfile()
                    end
                end)
            end)

            local panel = inst("Frame", {
                Name = "Panel",
                Size = UDim2.new(0, 800, 0, 520),
                Position = UDim2.new(0.5, 0, 0.5, 0),
                AnchorPoint = Vector2.new(0.5, 0.5),
                BackgroundColor3 = Palette.bg,
                BorderSizePixel = 0,
                ClipsDescendants = true,
                ZIndex = 2,
            }, gui)
            corner(panel, 14)
            stroke(panel, WHITE, 0.9)

            inst("TextLabel", {
                Name = "Title",
                Size = UDim2.new(1, -96, 0, 20),
                Position = UDim2.new(0, 18, 0, 10),
                BackgroundTransparency = 1,
                Font = Enum.Font.GothamBold,
                TextSize = 14,
                TextColor3 = Palette.text,
                TextXAlignment = Enum.TextXAlignment.Left,
                TextTruncate = Enum.TextTruncate.AtEnd,
                Text = Util.playerLabel(plr) .. "　资料",
                ZIndex = 4,
            }, panel)

            local subtitle = inst("TextLabel", {
                Name = "Subtitle",
                Size = UDim2.new(1, -96, 0, 16),
                Position = UDim2.new(0, 18, 0, 32),
                BackgroundTransparency = 1,
                Font = Enum.Font.Gotham,
                TextSize = 10,
                TextColor3 = Palette.text3,
                TextXAlignment = Enum.TextXAlignment.Left,
                TextTruncate = Enum.TextTruncate.AtEnd,
                Text = string.format("方块 %d 种 · 合计 %s · 场上 %d 个%s%s",
                    #info.blockFields, fmtInt(info.blockTotal or 0), info.blocks,
                    #info.saves > 0 and string.format(" · 保存 %d 个", #info.saves) or "",
                    (info.ignored or 0) > 0 and string.format(" · 另有 %d 项非道具", info.ignored) or ""),
                ZIndex = 4,
            }, panel)

            local closeBtn = inst("TextButton", {
                Name = "Close",
                Size = UDim2.new(0, 28, 0, 28),
                Position = UDim2.new(1, -40, 0, 12),
                BackgroundColor3 = Palette.raised,
                Text = "×",
                Font = Enum.Font.GothamBold,
                TextSize = 16,
                TextColor3 = Palette.text2,
                AutoButtonColor = false,
                BorderSizePixel = 0,
                ZIndex = 5,
            }, panel)
            corner(closeBtn, 6)
            closeBtn.MouseButton1Click:Connect(closeProfile)

            inst("Frame", {
                Name = "HeadLine",
                Size = UDim2.new(1, 0, 0, 1),
                Position = UDim2.new(0, 0, 0, HEAD_H - 1),
                BackgroundColor3 = Palette.raised,
                BorderSizePixel = 0,
                ZIndex = 3,
            }, panel)

            -- ---------------------------------------------------------- 两张卡片
            local function copyLines(title, items)
                local lines = { tostring(info.name) .. " · " .. title }
                for i = 1, #items do
                    lines[#lines + 1] = string.format("%s: %s", items[i].name, tostring(items[i].value))
                end
                return table.concat(lines, "\n")
            end

            local blockPane = makePane(panel, {
                name = "PaneBlocks",
                title = "方块库存",
                accent = Palette.accent,
                stat = "—",
                emptyText = "存档里没有方块类字段。",
                onCopy = function()
                    if setclipboard then
                        setclipboard(copyLines("方块库存", info.blockFields))
                        Notify.push("已复制方块库存 " .. tostring(#info.blockFields) .. " 项", "success")
                    end
                end,
            })

            local savePane = makePane(panel, {
                name = "PaneSave",
                title = "存档概览",
                accent = Palette.ok,
                stat = "—",
                emptyText = "没有方块以外的存档字段（金币、等级之类）。",
                onCopy = function()
                    if setclipboard then
                        setclipboard(copyLines("存档概览", info.otherFields))
                        Notify.push("已复制存档 " .. tostring(#info.otherFields) .. " 项", "success")
                    end
                end,
            })

            local function nonzeroOf(t)
                local n = 0
                for i = 1, #t do
                    if (tonumber(t[i].value) or 0) ~= 0 then
                        n = n + 1
                    end
                end
                return n
            end

            local blockTotal = info.blockTotal or 0
            if #info.blockFields > 0 and nonzeroOf(info.blockFields) == 0 then
                blockPane.setStat(string.format("%d 种 · 数值全为 0 · 场上 %d 个",
                    #info.blockFields, info.blocks))
            else
                -- 「图标 x/y」永远显示：既是状态，也是判断跑没跑新代码的标志
                local statText = string.format("%d 种 · 合计 %s · 场上 %d 个 · 图标 %d/%d",
                    #info.blockFields, fmtInt(blockTotal), info.blocks,
                    info.iconCount or 0, #info.blockFields)
                blockPane.setStat(statText)
            end
            blockPane.setItems(info.blockFields,
                (info.hasData and info.source == "catalog")
                    and "方块目录里没有他持有的道具。"
                    or (info.hasData and "存档里没有方块类字段。"
                        or "读不到对方的 Data。\n服务器没有把存档复制到客户端，只能看到场上方块数。"))

            local saveRows = {}
            for i = 1, #info.saves do
                saveRows[#saveRows + 1] = {
                    name = tostring(info.saves[i].name),
                    slot = info.saves[i].slot,
                    text = "",     -- 右侧留空：这行本身就是名字
                    value = 1,
                }
            end
            for i = 1, #info.otherFields do
                saveRows[#saveRows + 1] = info.otherFields[i]
            end

            local saveStat = string.format("%d 项", #info.otherFields)
            if #info.saves > 0 then
                saveStat = string.format("保存 %d 个", #info.saves)
            end
            if (info.ignored or 0) > 0 then
                saveStat = saveStat .. string.format(" · 已排除 %d 项工具/开关", info.ignored)
            end
            savePane.setStat(saveStat)
            savePane.setItems(saveRows,
                info.hasData and (info.source == "catalog"
                        and "没有读到保存的构建，也没有可汇总的数据。"
                        or "没有读到保存的构建。")
                    or "读不到对方的 Data。\n服务器没有把存档复制到客户端。")

            -- ---------------------------------------------------------- 窄屏分页签
            local tabBar = inst("Frame", {
                Name = "Tabs",
                BackgroundTransparency = 1,
                BorderSizePixel = 0,
                Visible = false,
                ZIndex = 3,
            }, panel)

            local activeTab = 1
            local tabs = {}

            local function paintTabs()
                for i = 1, #tabs do
                    local on = (i == activeTab)
                    tabs[i].TextColor3 = on and Palette.text or Palette.text2
                    tabs[i].BackgroundColor3 = on and Palette.accent or Palette.raised
                end
                blockPane.frame.Visible = (activeTab == 1)
                savePane.frame.Visible = (activeTab == 2)
            end

            local tabDefs = {
                { text = string.format("方块 %d", #info.blockFields) },
                { text = string.format("存档 %d", #info.otherFields) },
            }
            for i = 1, #tabDefs do
                local idx = i
                local btn = inst("TextButton", {
                    BackgroundColor3 = Palette.raised,
                    Text = tabDefs[i].text,
                    Font = Enum.Font.GothamBold,
                    TextSize = 11,
                    TextColor3 = Palette.text2,
                    AutoButtonColor = false,
                    BorderSizePixel = 0,
                    ZIndex = 4,
                }, tabBar)
                corner(btn, 7)
                btn.MouseButton1Click:Connect(function()
                    activeTab = idx
                    paintTabs()
                end)
                tabs[#tabs + 1] = btn
            end

            -- ---------------------------------------------------------- 页脚
            local foot = inst("Frame", {
                Name = "Foot",
                Size = UDim2.new(1, 0, 0, FOOT_H),
                BackgroundColor3 = Palette.surface,
                BorderSizePixel = 0,
                ZIndex = 3,
            }, panel)

            inst("Frame", {
                Size = UDim2.new(1, 0, 0, 1),
                BackgroundColor3 = Palette.raised,
                BorderSizePixel = 0,
                ZIndex = 4,
            }, foot)

            local copyAll = inst("TextButton", {
                Name = "CopyAll",
                Size = UDim2.new(0, 130, 0, 32),
                Position = UDim2.new(0, 14, 0.5, 0),
                AnchorPoint = Vector2.new(0, 0.5),
                BackgroundColor3 = Palette.raised,
                Text = "复制全部资料",
                Font = Enum.Font.GothamBold,
                TextSize = 11,
                TextColor3 = Palette.text,
                AutoButtonColor = false,
                BorderSizePixel = 0,
                ZIndex = 5,
            }, foot)
            corner(copyAll, 8)
            copyAll.MouseButton1Click:Connect(function()
                local lines = { string.format("%s · 方块 %d 种 · 存档 %d 项",
                    tostring(info.name), #info.blockFields, #info.otherFields) }
                if not info.hasData then
                    lines[#lines + 1] = "（读不到对方 Data）"
                end
                lines[#lines + 1] = "[方块库存]"
                for i = 1, #info.blockFields do
                    lines[#lines + 1] = string.format("%s: %s", info.blockFields[i].name, tostring(info.blockFields[i].value))
                end
                if #info.blockFields > (info.iconCount or 0) then
                    lines[#lines + 1] = "[缺图标的方块]（可发我补图片表）"
                    local miss = 0
                    for i = 1, #info.blockFields do
                        if not info.blockFields[i].asset and miss < 30 then
                            miss = miss + 1
                            lines[#lines + 1] = string.format("  %s (code=%s)",
                                tostring(info.blockFields[i].name), tostring(info.blockFields[i].code))
                        end
                    end
                end
                if info.source == "catalog" and (info.iconCount or 0) == 0 and #info.blockFields > 0 then
                    lines[#lines + 1] = "[图标字段]（目录条目里没找到可用图片字段，把这段发我）"
                    local cat = getCatalog()
                    local entry = cat and info.blockFields[1].code and cat.blocks[info.blockFields[1].code]
                    local shown = 0
                    for k, v in pairs(entry or {}) do
                        if shown < 24 then
                            shown = shown + 1
                            lines[#lines + 1] = string.format("  %s = %s", tostring(k), tostring(v))
                        end
                    end
                end
                lines[#lines + 1] = "[保存的构建]"
                if #info.saves == 0 then
                    lines[#lines + 1] = "（没读到保存名，下面附结构供排查）"
                    local depth = 0
                    local function walk(node)
                        if depth > 3 or #lines > 160 then
                            return
                        end
                        depth = depth + 1
                        local ok, kids = pcall(function()
                            return node:GetChildren()
                        end)
                        if ok and kids then
                            for i = 1, #kids do
                                local ch = kids[i]
                                local cls = "?"
                                pcall(function()
                                    cls = ch.ClassName
                                end)
                                lines[#lines + 1] = string.rep("  ", depth) .. tostring(cls) .. " \"" .. tostring(ch.Name) .. "\""
                                walk(ch)
                            end
                        end
                        depth = depth - 1
                    end
                    if plr then
                        walk(plr)
                    end
                else
                    for i = 1, #info.saves do
                        lines[#lines + 1] = tostring(info.saves[i].name)
                    end
                end
                lines[#lines + 1] = "[存档概览]"
                for i = 1, #info.otherFields do
                    lines[#lines + 1] = string.format("%s: %s", info.otherFields[i].name, tostring(info.otherFields[i].value))
                end
                if #info.unresolved > 0 then
                    lines[#lines + 1] = "[未识别名称]（还带着原名的，可发给我补别名）"
                    for i = 1, #info.unresolved do
                        lines[#lines + 1] = info.unresolved[i]
                    end
                end
                safe(function()
                    if setclipboard then
                        setclipboard(table.concat(lines, "\n"))
                        Notify.push("已复制 " .. tostring(info.name) .. " 的全部资料", "success")
                    end
                end)
            end)

            local doneBtn = inst("TextButton", {
                Name = "Done",
                Size = UDim2.new(0, 84, 0, 32),
                Position = UDim2.new(1, -98, 0.5, 0),
                AnchorPoint = Vector2.new(0, 0.5),
                BackgroundColor3 = Palette.raised,
                Text = "关闭",
                Font = Enum.Font.GothamBold,
                TextSize = 11,
                TextColor3 = Palette.text,
                AutoButtonColor = false,
                BorderSizePixel = 0,
                ZIndex = 5,
            }, foot)
            corner(doneBtn, 8)
            doneBtn.MouseButton1Click:Connect(closeProfile)

            -- ---------------------------------------------------------- 自适应布局
            local mode = "split"

            local function layout()
                local vw, vh = viewportSize()
                local w = math.floor(math.max(340, math.min(840, vw - 72)))
                local h = math.floor(math.max(300, math.min(560, vh - 72)))
                panel.Size = UDim2.new(0, w, 0, h)

                local contentW = w - PAD * 2
                local contentY = HEAD_H + 10
                local contentH = math.max(80, h - FOOT_H - contentY)

                mode = (contentW >= 560) and "split" or "tabs"

                foot.Size = UDim2.new(1, 0, 0, FOOT_H)
                foot.Position = UDim2.new(0, 0, 1, -FOOT_H)

                if mode == "split" then
                    tabBar.Visible = false
                    local pw = math.floor((contentW - GAP) / 2)
                    blockPane.frame.Visible = true
                    savePane.frame.Visible = true
                    blockPane.frame.Position = UDim2.new(0, PAD, 0, contentY)
                    blockPane.frame.Size = UDim2.new(0, pw, 0, contentH)
                    savePane.frame.Position = UDim2.new(0, PAD + pw + GAP, 0, contentY)
                    savePane.frame.Size = UDim2.new(0, pw, 0, contentH)
                else
                    tabBar.Visible = true
                    tabBar.Position = UDim2.new(0, PAD, 0, contentY)
                    tabBar.Size = UDim2.new(0, contentW, 0, TAB_H - 6)
                    local half = math.floor((contentW - 6) / 2)
                    tabs[1].Position = UDim2.new(0, 0, 0, 0)
                    tabs[1].Size = UDim2.new(0, half, 0, TAB_H - 8)
                    tabs[2].Position = UDim2.new(0, half + 6, 0, 0)
                    tabs[2].Size = UDim2.new(0, contentW - half - 6, 0, TAB_H - 8)

                    local paneY = contentY + TAB_H
                    local paneH = math.max(80, contentH - TAB_H)
                    blockPane.frame.Position = UDim2.new(0, PAD, 0, paneY)
                    blockPane.frame.Size = UDim2.new(0, contentW, 0, paneH)
                    savePane.frame.Position = UDim2.new(0, PAD, 0, paneY)
                    savePane.frame.Size = UDim2.new(0, contentW, 0, paneH)
                    paintTabs()
                end
            end

            layout()
            pcall(function()
                local cam = workspace.CurrentCamera
                if cam then
                    vpConn = cam:GetPropertyChangedSignal("ViewportSize"):Connect(layout)
                end
            end)

            mod.__profileLayout = layout
            mod.__profileMode = function()
                return mode
            end
        end

        mod.api.openProfile = function(plr)
            local ok, err = pcall(openProfile, plr)
            if not ok then
                Log.error("打开资料窗口失败：" .. tostring(err))
                return
            end
            -- 目录里找不到任何图片字段时明确说一次，别让人以为坏图了
            safe(function()
                local info = mod.api.profile(plr)
                if info.source == "catalog" and #info.blockFields > 0 and (info.iconCount or 0) == 0 then
                    Notify.push("方块目录里没有图片字段，已用首字母色块代替", "info")
                end
            end)
        end
        mod.api.closeProfile = closeProfile
    end,

    enable = function() end,

    disable = function() end,

    build = function(section, ui, mod)
        local list = ui:List(section, 180)

        local function render()
            ui:ClearList(list)
            local players = mod.api.list()
            if #players == 0 then
                ui:EmptyHint(list, "还没有读到玩家", "等角色加载完成后会出现，包括你自己")
                return
            end
            for i, plr in ipairs(players) do
                local isMe = mod.api.isSelf(plr)
                local shown = Util.playerLabel(plr)
                local btn = ui:ListButton(list, isMe and (shown .. " · 我") or shown, function()
                    mod.api["goto"](plr)
                end, i)

                local infoBtn = inst("TextButton", {
                    Size = UDim2.new(0, 56, 0, 26),
                    Position = UDim2.new(1, -122, 0, 0),
                    BackgroundColor3 = C_PANEL,
                    Text = "资料",
                    Font = Enum.Font.Gotham,
                    TextSize = 10,
                    TextColor3 = C_SUB,
                    AutoButtonColor = false,
                    BorderSizePixel = 0,
                }, btn)
                corner(infoBtn, 4)
                infoBtn.MouseButton1Click:Connect(function()
                    safe(function()
                        mod.api.openProfile(plr)
                    end)
                end)

                local copyBtn = inst("TextButton", {
                    Size = UDim2.new(0, 56, 0, 26),
                    Position = UDim2.new(1, -60, 0, 0),
                    BackgroundColor3 = C_PANEL,
                    Text = "复制",
                    Font = Enum.Font.Gotham,
                    TextSize = 10,
                    TextColor3 = C_SUB,
                    AutoButtonColor = false,
                    BorderSizePixel = 0,
                }, btn)
                corner(copyBtn, 4)
                copyBtn.MouseButton1Click:Connect(function()
                    mod.api.copyName(plr)
                end)
            end
        end

        render()
        ui:Button(section, "刷新玩家列表", render)
        task.spawn(function()
            while isAlive() do
                task.wait(5)
                safe(render)
            end
        end)
    end,
})

--===============================================================================================
-- 16.5 模块：碰撞箱甩飞（原 ReSwift 的 btn-fling / m3）
--===============================================================================================
Registry.register({
    id = "fling",
    alias = "甩飞",
    name = "碰撞箱甩飞",
    desc = "点列表里的玩家就一直甩，直到手动停止",

    state = {
        selectedName = "",      -- 当前正在甩的目标名字
    },

    init = function(c, mod)
        local st = mod.state
        local refs = mod.__refs or {}
        mod.__refs = refs

        st.selectedName = tostring(st.selectedName or "")
        st.flingRange = nil          -- 旧版参数，清掉
        st.flingDuration = nil

        -- 2.8.0 试过照抄参考脚本（引擎速度 × ping×2、上限 24 格、命中后松手），结果更糟：
        --   这游戏报的 AssemblyLinearVelocity 严重虚高，提前量把人送到十几格外，直接够不着。
        -- 回到 2.7.4 这套 —— 实测里"大部分情况都能甩飞"的版本：
        --   提前量用相邻帧实测位移算，最多 1 格；位置物理前后各写一次。
        local SELF_VELOCITY = 12000
        local SWEEP = 0.5                    -- 躯干内小幅横穿
        local LEAD_TIME = 0.10               -- 实测速度 × 0.1 秒
        local MAX_LEAD = 1.0                 -- 提前量硬上限（不到一个身位，保证还在碰撞体内）
        local HIT_SPEED = 150                -- 实测速度超过这个值算"真甩中了"

        local STEP_SIGNAL = RunService.PreSimulation or RunService.Stepped or RunService.Heartbeat
        local AFTER_SIGNAL = RunService.PostSimulation or RunService.Heartbeat

        local flingConn
        local flingConn2
        local flingToken = 0
        local activeFinish

        local function targetHRP(plr)
            local char = plr and plr.Character
            return char and char:FindFirstChild("HumanoidRootPart")
        end

        local function refreshStatus()
            if not refs.status then
                return
            end
            if st.flinging then
                refs.status.Text = "甩飞：正在甩 " .. tostring(st.flinging) .. "（无限制，关闭开关或取消选中才停）"
            elseif not mod.enabled then
                refs.status.Text = "甩飞：未启用（打开卡片右上角开关开始）"
            elseif st.selectedName and st.selectedName ~= "" then
                refs.status.Text = "甩飞：已选中 " .. tostring(st.selectedName)
                    .. "（目标不在线或没有角色，等他进对局后自动开始）"
            else
                refs.status.Text = "甩飞：已启用，先在下面的列表里选一个玩家"
            end
            if refs.dist then
                if st.flinging then
                    refs.dist.Text = string.format(
                        "距离 %.2f 格 · 贴合 %d%% · 目标速度 %d · 预判 %.1f 格 · 命中 %d 次",
                        tonumber(st.dist) or 0,
                        math.floor(tonumber(st.touch) or 0),
                        math.floor(tonumber(st.liveSpeed) or 0),
                        tonumber(st.lead) or 0,
                        math.floor(tonumber(st.hits) or 0))
                elseif (tonumber(st.peak) or 0) > 0 then
                    refs.dist.Text = string.format("上次甩飞：目标速度峰值 %d（超过 50 说明真被甩动了）",
                        math.floor(st.peak))
                else
                    refs.dist.Text = "与目标距离：—"
                end
            end
        end

        local function stopFling()
            flingToken = flingToken + 1
            if flingConn then
                pcall(function()
                    flingConn:Disconnect()
                end)
                flingConn = nil
            end
            if flingConn2 then
                pcall(function()
                    flingConn2:Disconnect()
                end)
                flingConn2 = nil
            end
            -- 必须走一次收尾：否则会把自己留在对方身上、AutoRotate 也回不来
            if activeFinish then
                local f = activeFinish
                activeFinish = nil
                pcall(f, "stop")
            end
            st.flinging = nil
            rawset(_G, "__OnyxFlingActive", nil)
            refreshStatus()
        end

        local function fling(plr)
            if not plr then
                return false, "没有可用的目标"
            end
            if plr == LocalPlayer then
                return false, "这是你自己"
            end

            local myChar = LocalPlayer.Character
            local myHRP = myChar and myChar:FindFirstChild("HumanoidRootPart")
            local hum = myChar and myChar:FindFirstChildOfClass("Humanoid")
            if not (myHRP and hum) then
                return false, "自己还没有角色（可能还没重生完成）"
            end
            if not targetHRP(plr) then
                return false, tostring(plr.Name) .. " 还没有角色"
            end

            stopFling()
            local token = flingToken

            local savedCF = myHRP.CFrame
            local savedLV = myHRP.AssemblyLinearVelocity
            local savedAV = myHRP.AssemblyAngularVelocity
            local savedAuto = hum.AutoRotate
            pcall(function()
                hum.AutoRotate = false
            end)

            local flip = false
            local finished = false
            local frame = 0
            local hits = 0
            local lastGoal             -- 本帧要待的位置，物理步结束后再摆一次
            local prevPos              -- 上一帧读到的目标位置，用来实测速度
            local velX, velY, velZ = 0, 0, 0
            local touchFrames, totalFrames = 0, 0   -- 「真贴上去」的帧占比，用来判断是贴不上还是推不动

            local function finish(why)
                if finished then
                    return
                end
                finished = true
                activeFinish = nil
                if flingConn then
                    pcall(function()
                        flingConn:Disconnect()
                    end)
                    flingConn = nil
                end
                if flingConn2 then
                    pcall(function()
                        flingConn2:Disconnect()
                    end)
                    flingConn2 = nil
                end
                -- 还原自身：不还原会被 12000 的速度直接甩出地图
                if myHRP.Parent then
                    pcall(function()
                        myHRP.CFrame = savedCF
                        myHRP.AssemblyLinearVelocity = savedLV
                        myHRP.AssemblyAngularVelocity = savedAV
                    end)
                end
                if hum.Parent then
                    pcall(function()
                        hum.AutoRotate = savedAuto
                    end)
                end
                st.flinging = nil
                st.dist = nil
                st.liveSpeed = 0
                st.lead = 0
                st.touch = 0
                rawset(_G, "__OnyxFlingActive", nil)
                refreshStatus()
                if why == "gone" then
                    Notify.push("甩飞中断：目标离开了或没有角色", "warning")
                elseif why == "dead" then
                    Notify.push("甩飞中断：自己已阵亡或角色被替换", "warning")
                end
            end

            st.flinging = tostring(plr.Name)
            st.selectedName = tostring(plr.Name)
            st.dist = nil
            st.peak = 0
            st.liveSpeed = 0
            st.lead = 0
            st.hits = 0
            rawset(_G, "__OnyxFlingActive", true)   -- 让「防甩飞」跳过自己
            refreshStatus()
            activeFinish = finish

            local function applyFling(dt)
                if token ~= flingToken then
                    finish("stop")
                    return
                end
                if not plr.Parent then
                    finish("gone")
                    return
                end
                local tHRP = targetHRP(plr)
                if not tHRP then
                    finish("gone")
                    return
                end
                if not myHRP.Parent or not hum.Parent or (hum.Health or 1) <= 0 then
                    finish("dead")
                    return
                end

                -- ① 只读位置，不读引擎速度（那个值不可信）
                local tPos
                local okRead = pcall(function()
                    tPos = tHRP.Position
                end)
                if not okRead or not tPos then
                    finish("gone")
                    return
                end
                local step = tonumber(dt) or 0.016
                if step <= 0 then
                    step = 0.016
                end

                -- ② 实测速度：相邻两帧位置差，平滑一次
                local dx3, dy3, dz3 = 0, 0, 0
                if prevPos then
                    dx3 = (tPos.X or 0) - (prevPos.X or 0)
                    dy3 = (tPos.Y or 0) - (prevPos.Y or 0)
                    dz3 = (tPos.Z or 0) - (prevPos.Z or 0)
                end
                prevPos = tPos
                local inst = math.sqrt(dx3 * dx3 + dy3 * dy3 + dz3 * dz3) / step
                if inst > 2000 then
                    -- 一帧跳几千格 = 复活/传送/换关，不是"在跑"，不能拿来当预判依据
                    velX, velY, velZ = 0, 0, 0
                else
                    velX = velX * 0.7 + (dx3 / step) * 0.3
                    velY = velY * 0.7 + (dy3 / step) * 0.3
                    velZ = velZ * 0.7 + (dz3 / step) * 0.3
                end
                local speed3 = math.sqrt(velX * velX + velY * velY + velZ * velZ)
                if speed3 < 3 then
                    -- 站着的角色也有微小抖动，预判必须是干干净净的 0
                    velX, velY, velZ = 0, 0, 0
                    speed3 = 0
                end
                st.liveSpeed = speed3

                if speed3 >= HIT_SPEED then
                    hits = hits + 1
                    st.hits = hits
                end

                -- ③ 预判量：只做水平，最多 1 格
                local dx = velX * LEAD_TIME
                local dz = velZ * LEAD_TIME
                local flat = math.sqrt(dx * dx + dz * dz)
                if flat > MAX_LEAD and flat > 0 then
                    local k = MAX_LEAD / flat
                    dx, dz = dx * k, dz * k
                    flat = MAX_LEAD
                end
                st.lead = flat

                -- ④ 贴进对方躯干，顶着 12000 的速度
                flip = not flip
                local side = flip and SWEEP or -SWEEP
                pcall(function()
                    local goal = tPos + Vector3.new(dx + side, 0, dz + side)
                    local cf = CFrame.new(goal) * (tHRP.CFrame - tHRP.CFrame.Position)
                    lastGoal = cf
                    myHRP.CFrame = cf
                    myHRP.AssemblyLinearVelocity = Vector3.new(SELF_VELOCITY, SELF_VELOCITY, SELF_VELOCITY)
                    myHRP.AssemblyAngularVelocity = Vector3.new(SELF_VELOCITY, SELF_VELOCITY, SELF_VELOCITY)
                end)

                -- ⑤ 采样与诊断：每帧算距离，界面每 0.2 秒刷一次
                frame = frame + 1
                local d
                pcall(function()
                    d = (myHRP.Position - tPos).Magnitude
                end)
                if d then
                    totalFrames = totalFrames + 1
                    if d <= 2 then
                        touchFrames = touchFrames + 1
                    end
                    st.touch = touchFrames / totalFrames * 100
                end
                if speed3 > (tonumber(st.peak) or 0) then
                    st.peak = speed3
                end
                if frame % 12 == 0 then
                    if d then
                        st.dist = d
                    end
                    refreshStatus()
                end
            end

            flingConn = on(STEP_SIGNAL, applyFling)

            -- 物理步已经按 12000 的速度把我们推出去两百格，这里必须把位置摆回来，
            -- 否则这一帧渲染出来的就是「人挂在目标天上」。
            flingConn2 = on(AFTER_SIGNAL, function()
                if token ~= flingToken then
                    return
                end
                local cf = lastGoal
                if cf and myHRP.Parent then
                    pcall(function()
                        myHRP.CFrame = cf
                    end)
                end
            end)

            -- 立刻贴一次，点下去就是已经在身上
            pcall(applyFling, 0.016)

            return true, "开始甩飞 " .. tostring(plr.Name) .. "（一直甩到手动停止）"
        end

        -- 除自己以外的全部玩家，按名字排序
        local function targets()
            local out = {}
            for _, plr in ipairs(Players:GetPlayers()) do
                if plr ~= LocalPlayer then
                    out[#out + 1] = plr
                end
            end
            table.sort(out, function(a, b)
                return tostring(a.Name) < tostring(b.Name)
            end)
            return out
        end

        local function selectedPlayer()
            local name = st.selectedName
            if not name or name == "" then
                return nil
            end
            for _, plr in ipairs(Players:GetPlayers()) do
                if plr.Name == name then
                    return plr
                end
            end
            return nil
        end

        -- 列表只负责「选谁」。真正甩不甩由模块开关决定：
        --   开关开 + 有选中 → 自动甩；换人 → 换甩对象；取消选中 → 停止。
        local function select(plr)
            if plr == LocalPlayer then
                return false, "这是你自己"
            end

            if not plr then
                st.selectedName = ""
                stopFling()
                refreshStatus()
                return true, "已取消选中，停止甩飞"
            end

            st.selectedName = tostring(plr.Name)
            refreshStatus()

            if not mod.enabled then
                return true, "已选中 " .. st.selectedName .. "（打开本模块开关即开始甩）"
            end
            if st.flinging == st.selectedName then
                return true, "已经在甩 " .. st.selectedName
            end
            return fling(plr)
        end

        mod.api = {
            fling = fling,
            select = select,
            selected = selectedPlayer,
            clearSelection = function()
                return select(nil)
            end,
            stopFling = function()
                stopFling()
                return true
            end,
            isFlinging = function()
                return st.flinging ~= nil
            end,
            targets = targets,
            refreshStatus = refreshStatus,
        }
    end,

    enable = function(c, mod)
        -- 开关打开：若已选目标就直接开始甩；没选就提示去选
        if not mod.api then
            return
        end
        task.spawn(function()
            task.wait(0.2)
            if not mod.enabled or not mod.api then
                return
            end
            local plr = mod.api.selected()
            if plr then
                -- 已经在甩就别重开：重开会先弹回原位再跳过去，看起来就是"卡好一会儿才能碰上"
                if mod.api.isFlinging and mod.api.isFlinging() then
                    return
                end
                local ok, msg = mod.api.fling(plr)
                if not ok then
                    Notify.push(msg, "warning")
                end
            else
                Notify.push("甩飞已开启：先在列表里选一个玩家", "info")
            end
        end)
    end,

    disable = function(c, mod)
        if mod.api then
            mod.api.stopFling()
        end
    end,

    build = function(section, ui, mod)
        local st = mod.state
        local refs = mod.__refs or {}
        mod.__refs = refs

        refs.status = ui:Label(section, "甩飞：待命（点列表里的玩家开始）")
        refs.dist = ui:Label(section, "与目标距离：—")

        ui:Button(section, "取消选中（停止甩飞）", function()
            if mod.api then
                local ok, msg = mod.api.clearSelection()
                Notify.push(msg, ok and "info" or "warning")
            end
        end)

        local list = ui:List(section, 220)

        local function render()
            ui:ClearList(list)
            if not mod.api then
                return
            end
            local players = mod.api.targets()
            if #players == 0 then
                ui:EmptyHint(list, "当前没有其他玩家", "有人加入服务器后会出现在这里")
                return
            end
            for i, plr in ipairs(players) do
                local active = (st.flinging == plr.Name)
                local picked = (st.selectedName == plr.Name)
                local shown = Util.playerLabel(plr)
                local label
                if active then
                    label = "● " .. shown .. "（甩飞中）"
                elseif picked then
                    label = "○ " .. shown .. "（已选中）"
                else
                    label = shown
                end
                local row = ui:ListButton(list, label, function()
                    safe(function()
                        local ok, msg = mod.api.select(plr)
                        Notify.push(msg, ok and "success" or "warning")
                        render()
                    end)
                end, i)
                if active or picked then
                    pcall(function()
                        row.BackgroundColor3 = Palette.accentSoft or row.BackgroundColor3
                    end)
                end
            end
        end

        render()
        ui:Button(section, "刷新玩家列表", render)
        safe(function()
            mod.api.refreshStatus()
        end)

        task.spawn(function()
            while isAlive() do
                task.wait(3)
                safe(render)
            end
        end)

        ui:Label(section, "列表只负责选人：点一下选中（○），开关打开时就会一直甩他；换人会换成甩新选中的人，取消选中即停止。")
        ui:Label(section, "原理：每帧把自己压进对方躯干内部（±0.5 格小横穿），自身速度顶到 12000，靠物理求解把他撞飞；位置每帧写两次（物理前、物理后），所以既撞得到、也不会飞走。")
        ui:Label(section, "提前量用「实际看到的位移」估算，最多 1 格；对方站着时严格为 0。别再让引擎自己报的速度参与计算，那个值虚高，会直接把人送出去。")
        ui:Label(section, "「目标速度」一直只有几十 = 还没中；跳到几百上千 = 甩中了。停止时自动还原你的位置与速度。")
    end,
})

--===============================================================================================
-- 16.6 模块：防甩飞（本地取消别人碰撞 + 异常速度钳制）
--===============================================================================================
Registry.register({
    id = "antifling",
    alias = "防甩飞",
    name = "防甩飞",
    desc = "取消别人角色对你的碰撞，并钳制异常速度",

    state = {
        speedLimit = 300,   -- 速度阈值（格/秒）
        spinLimit = 30,     -- 角速度阈值（弧度/秒）
        restore = true,     -- 触及时拉回上一帧的安全位置
        nocollide = true,   -- 本地取消其他玩家角色的碰撞（会穿模）
        triggers = 0,       -- 累计拦截次数
        stripped = 0,       -- 当前已剥离碰撞的部件数（运行时统计）
        watching = 0,       -- 当前监控的玩家数（运行时统计）
    },

    init = function(c, mod)
        local st = mod.state
        local refs = mod.__refs or {}
        mod.__refs = refs

        st.speedLimit = tonumber(st.speedLimit) or 300
        st.spinLimit = tonumber(st.spinLimit) or 30
        st.restore = st.restore ~= false
        st.nocollide = st.nocollide ~= false
        st.triggers = tonumber(st.triggers) or 0
        st.stripped, st.watching = 0, 0

        local running = false
        local conn
        local charConn
        local lastCF
        local warnedOnce = false
        local frame = 0

        -- 我们改过的部件（弱键），关闭时还原
        local touchedCollide = setmetatable({}, { __mode = "k" })
        -- player -> { char = 角色, parts = {部件...} }，避免每帧 GetDescendants
        local cache = {}

        local function rebuild(plr, ch)
            local parts = {}
            local ok, desc = pcall(function()
                return ch:GetDescendants()
            end)
            if ok and desc then
                for i = 1, #desc do
                    local p = desc[i]
                    local isPart = false
                    pcall(function()
                        isPart = p:IsA("BasePart")
                    end)
                    if isPart then
                        parts[#parts + 1] = p
                    end
                end
            end
            cache[plr] = { char = ch, parts = parts }
            return parts
        end

        -- 第一层：本地取消其他玩家角色的碰撞。
        -- 必须每帧扫：游戏或对方客户端随时可能把 CanCollide 写回 true，
        -- 之前 0.2 秒一次、而且只在开模块那一刻扫，就会出现"还能站在别人头上"。
        local function sweepCollisions()
            if not st.nocollide then
                st.stripped, st.watching = 0, 0
                return 0, 0
            end
            local mine = LocalPlayer.Character
            local okList, players = pcall(function()
                return Players:GetPlayers()
            end)
            if not okList or not players then
                return 0, 0
            end

            local watching = 0
            for i = 1, #players do
                local plr = players[i]
                -- 有些游戏不把 Character 挂到 Player 上，退回按名字在 workspace 找
                local ch
                if plr ~= LocalPlayer then
                    ch = plr.Character
                    if not ch then
                        pcall(function()
                            ch = workspace:FindFirstChild(plr.Name)
                        end)
                    end
                end
                if ch and ch ~= mine and ch.Parent then
                    local entry = cache[plr]
                    local parts
                    if entry and entry.char == ch then
                        parts = entry.parts
                    else
                        parts = rebuild(plr, ch)
                    end
                    watching = watching + 1
                    for j = 1, #parts do
                        local part = parts[j]
                        if part.Parent then
                            local cc
                            pcall(function()
                                cc = part.CanCollide
                            end)
                            if cc == true then
                                touchedCollide[part] = true
                                pcall(function()
                                    part.CanCollide = false
                                end)
                            end
                        end
                    end
                elseif cache[plr] then
                    cache[plr] = nil
                end
            end

            local n = 0
            for part in pairs(touchedCollide) do
                if part.Parent then
                    n = n + 1
                end
            end
            st.stripped = n
            st.watching = watching
            return n, watching
        end

        local function restoreCollisions()
            for part in pairs(touchedCollide) do
                if part.Parent then
                    pcall(function()
                        part.CanCollide = true
                    end)
                end
            end
            touchedCollide = setmetatable({}, { __mode = "k" })
            cache = {}
            st.stripped, st.watching = 0, 0
        end

        local function refresh()
            if not refs.stat then
                return
            end
            refs.stat.Text = string.format("监控 %d 人 · 已剥离 %d 个部件 · 拦截 %d 次",
                tonumber(st.watching) or 0, tonumber(st.stripped) or 0, tonumber(st.triggers) or 0)
        end

        local function stop()
            running = false
            if conn then
                pcall(function()
                    conn:Disconnect()
                end)
                conn = nil
            end
            restoreCollisions()
            lastCF = nil
            refresh()
        end

        local function start()
            if running then
                return true, "防甩飞已在运行"
            end
            running = true
            warnedOnce = false
            frame = 0

            local char = LocalPlayer.Character
            local hrp = char and char:FindFirstChild("HumanoidRootPart")
            lastCF = hrp and hrp.CFrame or nil

            charConn = on(LocalPlayer.CharacterAdded, function()
                lastCF = nil
            end)

            conn = on(RunService.Heartbeat, function()
                if not mod.enabled then
                    return
                end
                frame = frame + 1

                -- 第一层：碰撞剥离（自己甩人时也照做，互不影响）
                sweepCollisions()

                -- 第二层：异常速度/自旋钳制；自己正在甩人时跳过
                if rawget(_G, "__OnyxFlingActive") == true then
                    return
                end

                local ch = LocalPlayer.Character
                local root = ch and ch:FindFirstChild("HumanoidRootPart")
                local hum = ch and ch:FindFirstChildOfClass("Humanoid")
                if not (root and hum) or (hum.Health or 0) <= 0 then
                    lastCF = nil
                    return
                end

                local v = root.AssemblyLinearVelocity
                local w = root.AssemblyAngularVelocity
                if v.Magnitude > st.speedLimit or w.Magnitude > st.spinLimit then
                    st.triggers = (st.triggers or 0) + 1
                    pcall(function()
                        root.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
                        root.AssemblyAngularVelocity = Vector3.new(0, 0, 0)
                        if st.restore and lastCF then
                            root.CFrame = lastCF
                        end
                    end)
                    if not warnedOnce then
                        warnedOnce = true
                        Notify.push("检测到甩飞，已拦截并回位", "warning")
                    end
                else
                    lastCF = root.CFrame
                end

                if frame % 30 == 0 then
                    refresh()
                end
            end)

            -- 开启瞬间先扫一次，面板立刻有数字
            sweepCollisions()
            refresh()
            return true, string.format("防甩飞已开启：监控 %d 人，已剥离 %d 个部件",
                tonumber(st.watching) or 0, tonumber(st.stripped) or 0)
        end

        mod.api = {
            start = start,
            stop = stop,
            isRunning = function()
                return running
            end,
            refresh = refresh,
            sweepCollisions = function()
                local n, w = sweepCollisions()
                refresh()
                return n, w
            end,
            restoreCollisions = function()
                restoreCollisions()
                refresh()
            end,
            resetCount = function()
                st.triggers = 0
                refresh()
            end,
        }
    end,

    enable = function(c, mod)
        if not mod.api then
            return
        end
        local ok, msg = mod.api.start()
        if not ok then
            Notify.push(msg, "warning")
        end
    end,

    disable = function(c, mod)
        if mod.api then
            mod.api.stop()
        end
    end,

    build = function(section, ui, mod)
        local st = mod.state
        local refs = mod.__refs or {}
        mod.__refs = refs

        refs.stat = ui:Label(section, string.format("监控 %d 人 · 已剥离 %d 个部件 · 拦截 %d 次",
            tonumber(st.watching) or 0, tonumber(st.stripped) or 0, tonumber(st.triggers) or 0))

        ui:Toggle(section, "取消其他玩家的碰撞（防贴身推，会穿模）", st.nocollide, function(on)
            st.nocollide = on
            Store:set("antifling.nocollide", on)
            if mod.api then
                if on then
                    mod.api.sweepCollisions()
                else
                    mod.api.restoreCollisions()
                end
            end
        end)

        ui:Toggle(section, "触及时拉回上一帧位置", st.restore, function(on)
            st.restore = on
            Store:set("antifling.restore", on)
        end)

        ui:Slider(section, "速度阈值（格/秒）", 100, 2000, 50, st.speedLimit, function(v)
            st.speedLimit = v
            Store:set("antifling.speed", v)
        end)

        ui:Slider(section, "自旋阈值（弧度/秒）", 10, 200, 5, st.spinLimit, function(v)
            st.spinLimit = v
            Store:set("antifling.spin", v)
        end)

        ui:Button(section, "立即剥离一次（看数字是否在涨）", function()
            if not mod.api then
                return
            end
            local n, w = mod.api.sweepCollisions()
            Notify.push(string.format("监控 %d 人，已剥离 %d 个部件", w or 0, n or 0),
                (n or 0) > 0 and "success" or "warning")
        end)

        ui:Button(section, "清零拦截计数", function()
            if mod.api then
                mod.api.resetCount()
            end
            Notify.push("拦截计数已清零", "info")
        end)

        ui:Label(section, "第一层：每帧把其他玩家角色部件的 CanCollide 设为 false（只在你本地生效），所以他压不进你身体、你也站不到他头上。")
        ui:Label(section, "第二层：每帧检查自己的速度与自旋，超过阈值就清零并拉回原位——别人的甩飞靠的就是把巨大速度传到你身上。")
        ui:Label(section, "「监控 N 人 · 已剥离 M 个部件」是关键：N 为 0 说明没读到其他玩家角色；M 一直是 0 说明游戏在把 CanCollide 写回去。")
    end,
})

--===============================================================================================
-- 17. 模块：Stats（原 TopStatusWidgetController）
--===============================================================================================
Registry.register({
    id = "stats",
    alias = "状态",
    name = "状态信息",
    desc = "实时帧率与网络延迟",

    state = { show = false },

    init = function(c, mod)
        local st = mod.state
        local pg = LocalPlayer:WaitForChild("PlayerGui")
        local gui = inst("ScreenGui", {
            Name = "OnyxStats",
            ResetOnSpawn = false,
            IgnoreGuiInset = true,
            DisplayOrder = 997,
        }, pg)
        local lbl = inst("TextLabel", {
            AnchorPoint = Vector2.new(0.5, 0),
            Position = UDim2.new(0.5, 0, 0, 12),
            Size = UDim2.new(0, 0, 0, 28),
            AutomaticSize = Enum.AutomaticSize.X,
            BackgroundColor3 = Palette.surface,
            BackgroundTransparency = 0.7,
            BorderSizePixel = 0,
            Font = Enum.Font.GothamBlack,
            TextSize = 13,
            TextColor3 = Palette.accentInk,
            TextTransparency = 0,
            TextStrokeColor3 = Palette.text,
            TextStrokeTransparency = 0.22,
            TextXAlignment = Enum.TextXAlignment.Center,
            Text = "帧率 -- · 最长帧 -- ms · 延迟 -- 毫秒 · 脚本 -- ms/s",
        }, gui)
        inst("UIPadding", {
            PaddingLeft = UDim.new(0, 10),
            PaddingRight = UDim.new(0, 10),
        }, lbl)
        corner(lbl, 8)
        stroke(lbl, WHITE, 0.92)

        mod.__setVisible = function(v)
            lbl.Visible = v
        end

        mod.api = {
            setVisible = function(v)
                mod.__setVisible(v and true or false)
            end,
            -- 自上次调用以来的各模块逐帧耗时，按总耗时降序
            perf = function()
                local rows = {}
                for id, v in pairs(Perf.byModule) do
                    rows[#rows + 1] = { id = id, sum = v.sum or 0, worst = v.worst or 0 }
                end
                table.sort(rows, function(a, b)
                    return a.sum > b.sum
                end)

                local out = {
                    {
                        text = string.format("接入 %d 个逐帧回调 · 上一秒 %d 次调用 · 合计 %.2f ms",
                            Perf.tracked, Perf.lastCalls or 0, Perf.lastMs or 0),
                    },
                }
                for i = 1, #rows do
                    local id = rows[i].id
                    out[#out + 1] = {
                        id = id,
                        sum = rows[i].sum,
                        worst = rows[i].worst,
                        text = string.format("%s · 累计 %.2f ms · 单次峰 %.2f ms",
                            id, rows[i].sum * 1000, rows[i].worst * 1000),
                    }
                    -- 读完就清零，下次点按钮看的是新一段
                    local slot = Perf.byModule[id]
                    if slot then
                        slot.sum = 0
                        slot.worst = 0
                    end
                end
                return out
            end,
            last = function()
                return Perf.lastMs or 0
            end,
        }
        mod.__setVisible(st.show)

        -- 按渲染帧计数：固定间隔的循环只能数出 1/间隔 次，得到的不是真实帧率
        -- 同时记录这一秒里最长的一帧：平均帧率正常但最长帧很高，就是"看着卡但帧率不掉"
        local frames, last = 0, os.clock()
        local prev, worst = os.clock(), 0
        on(RunService.RenderStepped, function()
            local now = os.clock()
            local dt = now - prev
            prev = now
            if dt > 0 and dt < 5 and dt > worst then
                worst = dt
            end

            frames = frames + 1
            local elapsed = now - last
            if elapsed < 1 then
                return
            end
            local fps = math.floor(frames / elapsed + 0.5)
            local spike = math.floor(worst * 1000 + 0.5)
            frames, last, worst = 0, now, 0

            -- 本脚本在一秒内占用的主线程时间（只含挂在 RunService 上的回调）
            local scriptMs = Perf.total * 1000
            Perf.lastMs = scriptMs
            Perf.lastCalls = Perf.calls
            Perf.total, Perf.worst, Perf.calls = 0, 0, 0

            local ping = 0
            safe(function()
                local stats = game:GetService("Stats")
                ping = math.floor(stats.Network.ServerStatsItem["Data Ping"]:GetValue())
            end)
            if st.show then
                local scriptText
                if Perf.tracked == 0 then
                    scriptText = "脚本 未接入"
                elseif scriptMs < 0.05 then
                    scriptText = "脚本 <0.1 ms/s"
                else
                    scriptText = string.format("脚本 %.1f ms/s", scriptMs)
                end
                -- 甩飞状态直接挂到状态条上：不用打开面板就能看出
                -- "没在甩" / "在甩但贴不上" / "贴上了在推" 是哪一种
                local flingText = ""
                safe(function()
                    local fm = Registry.get("fling")
                    local fs = fm and fm.state
                    if not fm then
                        return
                    end
                    if fs and fs.flinging then
                        flingText = string.format(" · 甩飞 %s 距%.1f 贴合%d%% 目标速%d 命中%d",
                            tostring(fs.flinging),
                            tonumber(fs.dist) or -1,
                            math.floor(tonumber(fs.touch) or 0),
                            math.floor(tonumber(fs.liveSpeed) or 0),
                            math.floor(tonumber(fs.hits) or 0))
                    elseif fm.enabled then
                        flingText = " · 甩飞 已开·待命中"
                    else
                        flingText = " · 甩飞 关"
                    end
                end)
                lbl.Text = string.format("帧率 %d · 最长帧 %d ms · 延迟 %d 毫秒 · %s%s",
                    fps, spike, ping, scriptText, flingText)
            end
        end)
    end,

    enable = function(c, mod)
        mod.state.show = true
        mod.__setVisible(true)
    end,

    disable = function(c, mod)
        mod.state.show = false
        mod.__setVisible(false)
    end,

    build = function(section, ui, mod)
        local row = ui:List(section, 140)
        ui:Button(section, "性能诊断（哪个模块最吃帧）", function()
            ui:ClearList(row)
            local list = (mod.api and mod.api.perf and mod.api.perf()) or {}
            if #list == 0 then
                ui:EmptyHint(row, "还没有逐帧回调", "模块刚启用时统计为 0，等几秒再点")
                return
            end
            for i = 1, math.min(#list, 10) do
                ui:ListButton(row, list[i].text, function() end, i)
            end
        end)

        ui:Label(section, "状态条最后一项「脚本」是本脚本每秒占用的主线程时间；前三项是游戏整体表现。显示「未接入」说明统计没挂上，属于异常。")
        ui:Label(section, "脚本几毫秒、最长帧却上百毫秒时，卡顿来自游戏（资源流送、物理、垃圾回收），不是脚本。")
    end,
})

--===============================================================================================
-- 18. 模块：Settings（主题 / 配置）
--===============================================================================================
Registry.register({
    id = "settings",
    alias = "设置",
    name = "设置",
    desc = "主题色、配置管理",

    state = { accent = "7A5CFF" },

    init = function(c, mod)
        mod.api = {
            setAccent = function(hex)
                mod.state.accent = hex
                Store:set("settings.accent", hex)
                -- 只通过 ctx 访问界面，不依赖任何模块或全局
                if c.ui then
                    safe(function()
                        c.ui:SetAccent(Color3.fromHex("#" .. hex))
                    end)
                end
            end,
        }
    end,

    enable = function() end,
    disable = function() end,

    build = function(section, ui, mod)
        ui:Label(section, "主题色会立即应用到所有分区。")

        local presets = {
            { name = "紫罗兰", hex = "7A5CFF" },
            { name = "青蓝",   hex = "34C4E8" },
            { name = "薄荷",   hex = "44BE78" },
            { name = "琥珀",   hex = "E6A846" },
            { name = "品红",   hex = "E0559B" },
        }
        for _, p in ipairs(presets) do
            ui:Button(section, "主题 · " .. p.name, function()
                mod.api.setAccent(p.hex)
            end)
        end

        ui:Input(section, "自定义颜色（6 位 HEX，不带 #）", "例如 7A5CFF", mod.state.accent or "", function(text)
            local hex = string.upper((tostring(text):gsub("[^%x]", "")))
            if #hex ~= 6 then
                Notify.push("HEX 需要 6 位十六进制，例如 7A5CFF", "warning")
                return
            end
            if mod.api then
                mod.api.setAccent(hex)
                Notify.push("主题色已改为 #" .. hex, "success")
            end
        end)

        ui:Button(section, "保存配置到本地", function()
            Store:flush()
            Notify.push("配置已保存", "success")
        end)

        ui:Button(section, "重置全部配置", function()
            Store.data = {}
            Store:flush()
            Notify.push("已清空配置，重新执行脚本后生效", "warning")
        end)
    end,
})

--===============================================================================================
-- 19. 启动：构建界面、恢复状态、导出 API
--===============================================================================================
-- 上一次实例已在文件头部销毁，这里只补一条日志
if HAD_PREV then
    Log.info("已销毁上一次执行的实例" .. (PURGED > 0 and ("，另清理残留界面 " .. tostring(PURGED) .. " 个") or ""))
elseif PURGED > 0 then
    Log.info("已清理残留界面 " .. tostring(PURGED) .. " 个")
end

local ui = UIKit.new()
ctx.ui = ui   -- 界面作为统一上下文注入，模块之间不互相持有引用

_G.Onyx = {
    __loaded  = true,
    version   = VERSION,
    ui        = ui,
    bus       = Bus,
    store     = Store,
    modules   = Registry.modules,
    order     = Registry.order,
}

-- 状态恢复（在 init/build 之前完成，保证控件显示与真实值一致）
for _, mod in ipairs(Registry.order) do
    local savedState = Store:get("m." .. mod.id)
    if type(savedState) == "table" then
        for k, v in pairs(savedState) do
            mod.state[k] = v
        end
    end
end

-- 先初始化：保证 build 内部可以直接使用 mod.api（如关卡扫描、玩家列表）
for _, mod in ipairs(Registry.order) do
    if not mod.__initialized then
        if mod.init then
            -- 让逐帧统计知道这段连接属于哪个模块
            Perf.owner = mod.id
            local ok, err = pcall(mod.init, ctx, mod)
            Perf.owner = "core"
            if not ok then
                Log.error("初始化失败 [" .. mod.id .. "]: " .. tostring(err))
            end
        end
        mod.__initialized = true
    end
end

-- 模块分组：让列表有清晰层次，而不是一长串并列条目
local GROUPS = {
    { title = "角色能力",   ids = { "movement", "shrink", "farm", "antiafk" } },
    { title = "载具与建造", ids = { "vehicle", "troll", "ruler", "wrench" } },
    { title = "对抗防护",   ids = { "antiiso", "noballoon", "antifling" } },
    { title = "甩飞",       ids = { "fling" } },
    { title = "画面与世界", ids = { "visuals", "physics" } },
    { title = "位置与联机", ids = { "teleport", "serverhop", "shop" } },
    { title = "交互工具",   ids = { "tools", "players", "misc" } },
    { title = "系统",       ids = { "stats", "settings" } },
}

local groupOf = {}
for _, g in ipairs(GROUPS) do
    local grp = ui:Group(g.title)
    for _, id in ipairs(g.ids) do
        groupOf[id] = grp
    end
end
local otherGroup
for _, mod in ipairs(Registry.order) do
    if not groupOf[mod.id] then
        otherGroup = otherGroup or ui:Group("其他")
        groupOf[mod.id] = otherGroup
    end
end

-- 构建每个模块的卡片
for _, mod in ipairs(Registry.order) do
    local section = ui:Section(groupOf[mod.id], mod.name, mod.desc, function(want)
        Registry.setEnabled(mod.id, want)
    end)
    mod.__section = section
    section:SetOn(mod.enabled)
    if mod.build then
        local ok, err = pcall(mod.build, section, ui, mod)
        if not ok then
            Log.error("构建界面失败 [" .. mod.id .. "]: " .. tostring(err))
            section:Fail(err)
        end
    end
    local controls = 0
    for _, child in ipairs(section.body:GetChildren()) do
        if child:IsA("GuiObject") then
            controls = controls + 1
        end
    end
    section:SetMeta(controls)
end

-- 默认开启的基础模块（可在界面里关掉）
local AUTO_ENABLE = { antiafk = true, stats = true }

for _, mod in ipairs(Registry.order) do
    local want = Store:get("enabled." .. mod.id)
    if want == nil then
        want = AUTO_ENABLE[mod.id] or false
    end
    if want then
        task.spawn(function()
            Registry.setEnabled(mod.id, true)
        end)
    end
end

-- 状态持久化钩子：模块停用/启用时写盘
Bus.moduleEnabled:Connect(function(id)
    local mod = Registry.modules[id]
    if mod and Life.alive then
        Store:set("m." .. id, mod.state)
    end
end)
Bus.moduleDisabled:Connect(function(id)
    local mod = Registry.modules[id]
    if mod and Life.alive then
        Store:set("m." .. id, mod.state)
    end
end)

-- 界面与状态同步：启用数量、卡片开关、底部提示
local function refreshUiStats()
    local on = 0
    for _, mod in ipairs(Registry.order) do
        if mod.enabled then
            on = on + 1
        end
        -- 统一对齐卡片开关状态：批量操作时已启用的模块不会触发事件
        if mod.__section then
            mod.__section:SetOn(mod.enabled)
        end
    end
    ui:SetStats(on, #Registry.order)
    if on == 0 then
        ui:Status("当前没有启用任何模块")
    else
        ui:Status("已启用 " .. tostring(on) .. " 个模块 · 配置已自动保存")
    end
end

Bus.moduleEnabled:Connect(function(id)
    local mod = Registry.get(id)
    if mod and mod.__section then
        mod.__section:SetOn(true)
    end
    refreshUiStats()
end)

Bus.moduleDisabled:Connect(function(id)
    local mod = Registry.get(id)
    if mod and mod.__section then
        mod.__section:SetOn(false)
    end
    refreshUiStats()
end)

-- 概览条上的批量开关
ui.onAllToggle = function(want)
    for _, mod in ipairs(Registry.order) do
        Registry.setEnabled(mod.id, want)
    end
    refreshUiStats()
    Notify.push(want and "已启用全部模块" or "已停用全部模块", "info")
end

-- 快捷操作：把最常用的三个动作提到首屏
ui:SetQuickActions({
    { "回出生点", function()
        local ok = Registry.call("teleport", "toSpawn")
        if not ok then
            Notify.push("传送失败，请稍后再试", "warning")
        end
    end },
    { "跳到人少的服", function()
        Registry.call("serverhop", "hop")
    end },
    { "保存配置", function()
        Store:flush()
        Notify.push("配置已保存", "success")
    end },
})

refreshUiStats()

-- 周期性持久化：滑块等参数调整后无需重新开关也能保存
task.spawn(function()
    while isAlive() do
        task.wait(20)
        for _, mod in ipairs(Registry.order) do
            if mod.enabled then
                safe(function()
                    Store:set("m." .. mod.id, mod.state)
                end)
            end
        end
    end
end)

Keys.bind("End", function()
    for _, mod in ipairs(Registry.order) do
        if mod.enabled then
            Registry.setEnabled(mod.id, false)
        end
    end
    Notify.push("已停用全部模块，可在面板中重新开启", "warning")
end, "紧急全部停用")

-- 主题恢复
local savedAccent = Store:get("settings.accent", "7A5CFF")
if type(savedAccent) == "string" then
    safe(function()
        ui:SetAccent(Color3.fromHex("#" .. savedAccent))
    end)
end

-- 对外 API
function _G.Onyx.get(id)
    return Registry.get(id)
end

function _G.Onyx.enable(id)
    return Registry.setEnabled(id, true)
end

function _G.Onyx.disable(id)
    return Registry.setEnabled(id, false)
end

function _G.Onyx.toggle(id, state)
    if state == nil then
        local mod = Registry.get(id)
        state = not (mod and mod.enabled)
    end
    return Registry.setEnabled(id, state)
end

function _G.Onyx.call(id, method, ...)
    return Registry.call(id, method, ...)
end

function _G.Onyx.notify(text, kind)
    Notify.push(text, kind)
end

-- 导出当前配置与开关状态：热重载时由新实例继承，无需重新设置
function _G.Onyx.exportState()
    local data = {}
    for k, v in pairs(Store.data) do
        data[k] = v
    end
    local enabled = {}
    for _, mod in ipairs(Registry.order) do
        -- 直接用模块当前状态覆盖，滑块等尚未落盘的最新值也不会丢
        data["m." .. mod.id] = mod.state
        enabled[mod.id] = mod.enabled
    end
    return { data = data, enabled = enabled }
end

function _G.Onyx.list()
    local out = {}
    for _, mod in ipairs(Registry.order) do
        out[#out + 1] = {
            id = mod.id,
            alias = mod.alias,
            name = mod.name,
            enabled = mod.enabled,
        }
    end
    return out
end

function _G.Onyx.unload()
    -- ① 先落旗标：常驻循环立即停止，且不再写盘
    if not Life.alive then
        return
    end
    Life.alive = false

    -- ② 停用全部模块（各自释放私有资源）
    for _, mod in ipairs(Registry.order) do
        if mod.enabled then
            pcall(function()
                Registry.setEnabled(mod.id, false)
            end)
        end
        if mod.destroy then
            pcall(mod.destroy)
        end
    end

    -- ③ 断开所有登记过的连接
    disposeConnections()

    -- ④ 销毁本脚本创建的全部界面（含通知、状态条、ESP 标签）
    purgeGuis()

    _G.Onyx = nil
end

Log.info("已加载 v" .. VERSION .. " · 模块数: " .. tostring(#Registry.order))
Notify.push("Onyx 已加载（共 " .. tostring(#Registry.order) .. " 个模块）", "success")

return _G.Onyx
