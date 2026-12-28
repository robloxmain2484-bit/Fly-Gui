--[[
    Universal Suite: Fly / ESP / Aimbot / Silent Aim + GUI
    Requires an executor that provides: Drawing, hookmetamethod, getnamecallmethod,
    checkcaller, newcclosure. gethui is optional.
    Not tested in a live game by the author of this file.

    Keybinds (changeable in Config.Keys):
      RightShift  show/hide menu
      F           toggle fly
      RMB (hold)  aimbot
      Fly: WASD + Space (up) + LeftControl (down)
]]

local Players          = game:GetService("Players")
local RunService       = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace        = game:GetService("Workspace")
local CoreGui          = game:GetService("CoreGui")

local LocalPlayer = Players.LocalPlayer
local Mouse       = LocalPlayer:GetMouse()

local genv = (getgenv and getgenv()) or _G
if genv.UniversalSuite and genv.UniversalSuite.Unload then
    pcall(genv.UniversalSuite.Unload)
end

---------------------------------------------------------------------
-- Capability detection
---------------------------------------------------------------------
local hasDrawing = pcall(function()
    local d = Drawing.new("Line")
    d:Remove()
end)
local hasHooks = (hookmetamethod ~= nil) and (getnamecallmethod ~= nil)
    and (checkcaller ~= nil) and (newcclosure ~= nil)

if not hasDrawing then warn("[Suite] Drawing API missing: ESP and FOV circles disabled.") end
if not hasHooks then warn("[Suite] hookmetamethod/getnamecallmethod/checkcaller/newcclosure missing: silent aim disabled.") end

---------------------------------------------------------------------
-- Config and state
---------------------------------------------------------------------
local Config = {
    -- Aimbot
    Aimbot        = false,
    AimFOV        = 150,       -- pixels, radius around the mouse cursor
    AimSmooth     = 5,         -- 1 = instant, higher = slower
    AimPart       = "Head",    -- "Head" or "HumanoidRootPart"
    AimWallCheck  = true,
    ShowAimFOV    = true,
    -- Silent aim
    SilentAim     = false,
    SilentFOV     = 200,
    SilentHitChance = 100,     -- percent, rolled once per frame
    SilentWallCheck = true,
    ShowSilentFOV = false,
    SilentPrediction = 0,      -- seconds of target velocity added to the aim point; 0 = off (uncalibrated)
    SilentDebug   = false,     -- print which hooked calls the game makes
    -- Shared
    TeamCheck     = true,
    -- ESP
    ESP           = false,
    ESPBox        = true,
    ESPName       = true,
    ESPHealth     = true,
    ESPDistance   = true,
    ESPTracers    = false,
    ESPMaxDistance = 2000,     -- studs
    -- Fly
    Fly           = false,
    FlySpeed      = 60,        -- studs per second
    Keys = {
        Menu = Enum.KeyCode.RightShift,
        Fly  = Enum.KeyCode.F,
    },
}

local State = {
    SilentTarget = nil, -- BasePart or nil, refreshed every frame
    SilentPos = nil,    -- Vector3 aim point (with prediction), refreshed every frame
    Camera = nil,
    Counters = {},
    LastDebug = 0,
    Unloaded = false,
}

local connections = {}
local function track(conn) connections[#connections + 1] = conn; return conn end

---------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------
local function getCamera() return Workspace.CurrentCamera end

local function getParts(player)
    local char = player.Character
    if not char then return nil end
    local hum  = char:FindFirstChildOfClass("Humanoid")
    local root = char:FindFirstChild("HumanoidRootPart")
    if not hum or not root or hum.Health <= 0 then return nil end
    return char, hum, root
end

local function isEnemy(player)
    if player == LocalPlayer then return false end
    if not Config.TeamCheck then return true end
    -- If either side has no team, treat as enemy (many games have no teams).
    if player.Team == nil or LocalPlayer.Team == nil then return true end
    return player.Team ~= LocalPlayer.Team
end

local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
rayParams.IgnoreWater = true

local function isVisible(part, targetChar)
    local cam = getCamera()
    if not cam then return false end
    local origin = cam.CFrame.Position
    rayParams.FilterDescendantsInstances = { LocalPlayer.Character, targetChar }
    local hit = Workspace:Raycast(origin, part.Position - origin, rayParams)
    return hit == nil
end

-- Returns closest valid target part to the mouse within fov pixels.
local function getClosestTarget(fov, partName, wallCheck)
    local cam = getCamera()
    if not cam then return nil end
    local mousePos = UserInputService:GetMouseLocation()
    local bestPart, bestPlayer, bestDist = nil, nil, fov

    for _, player in ipairs(Players:GetPlayers()) do
        if isEnemy(player) then
            local char, _, root = getParts(player)
            if char then
                local part = char:FindFirstChild(partName) or root
                local sp = cam:WorldToViewportPoint(part.Position)
                if sp.Z > 0 then
                    local d = (Vector2.new(sp.X, sp.Y) - mousePos).Magnitude
                    if d < bestDist and (not wallCheck or isVisible(part, char)) then
                        bestDist, bestPart, bestPlayer = d, part, player
                    end
                end
            end
        end
    end
    return bestPart, bestPlayer
end

---------------------------------------------------------------------
-- Silent aim hooks (inactive unless Config.SilentAim and a target exists)
---------------------------------------------------------------------
local oldNamecall, oldIndex

local function redirectDirection(origin, magnitude)
    return (State.SilentPos - origin).Unit * magnitude
end

local function bump(name)
    if Config.SilentDebug then
        State.Counters[name] = (State.Counters[name] or 0) + 1
    end
end

local function silentActive()
    return State.SilentPos ~= nil and Config.SilentAim and not State.Unloaded
end

if hasHooks then
    local ok, err = pcall(function()
        oldNamecall = hookmetamethod(game, "__namecall", newcclosure(function(self, ...)
            local method = getnamecallmethod()
            if silentActive() and not checkcaller() then
                if self == Workspace then
                    if method == "Raycast" then
                        local origin, direction, params = ...
                        if typeof(origin) == "Vector3" and typeof(direction) == "Vector3"
                            and direction.Magnitude > 0 then
                            bump("Workspace:Raycast")
                            return oldNamecall(self, origin, redirectDirection(origin, direction.Magnitude), params)
                        end
                    elseif method == "FindPartOnRay" or method == "FindPartOnRayWithIgnoreList"
                        or method == "FindPartOnRayWithWhitelist" then
                        local args = table.pack(...)
                        local ray = args[1]
                        if typeof(ray) == "Ray" and ray.Direction.Magnitude > 0 then
                            bump("Workspace:" .. method)
                            args[1] = Ray.new(ray.Origin, redirectDirection(ray.Origin, ray.Direction.Magnitude))
                            return oldNamecall(self, table.unpack(args, 1, args.n))
                        end
                    end
                elseif (method == "ViewportPointToRay" or method == "ScreenPointToRay")
                    and self == State.Camera then
                    local ray = oldNamecall(self, ...)
                    if typeof(ray) == "Ray" and ray.Direction.Magnitude > 0 then
                        bump("Camera:" .. method)
                        return Ray.new(ray.Origin, redirectDirection(ray.Origin, ray.Direction.Magnitude))
                    end
                    return ray
                end
            end
            return oldNamecall(self, ...)
        end))

        oldIndex = hookmetamethod(game, "__index", newcclosure(function(self, key)
            if silentActive() and self == Mouse and not checkcaller() then
                if key == "Hit" then
                    bump("Mouse.Hit")
                    return CFrame.new(State.SilentPos)
                elseif key == "Target" then
                    bump("Mouse.Target")
                    return State.SilentTarget
                elseif key == "UnitRay" and State.Camera then
                    bump("Mouse.UnitRay")
                    local origin = State.Camera.CFrame.Position
                    return Ray.new(origin, (State.SilentPos - origin).Unit)
                end
            end
            return oldIndex(self, key)
        end))
    end)
    if not ok then
        warn("[Suite] Hook install failed: " .. tostring(err))
        hasHooks = false
    end
end

---------------------------------------------------------------------
-- ESP
---------------------------------------------------------------------
local espObjects = {}

local function newDrawing(kind, props)
    local d = Drawing.new(kind)
    for k, v in pairs(props) do d[k] = v end
    return d
end

local function createESP(player)
    if not hasDrawing or espObjects[player] or player == LocalPlayer then return end
    espObjects[player] = {
        Box     = newDrawing("Square", { Thickness = 1, Filled = false, Color = Color3.fromRGB(255, 70, 70), Visible = false }),
        Name    = newDrawing("Text",   { Size = 13, Center = true, Outline = true, Color = Color3.new(1, 1, 1), Visible = false }),
        Info    = newDrawing("Text",   { Size = 12, Center = true, Outline = true, Color = Color3.fromRGB(200, 200, 200), Visible = false }),
        Health  = newDrawing("Line",   { Thickness = 2, Color = Color3.fromRGB(80, 255, 80), Visible = false }),
        Tracer  = newDrawing("Line",   { Thickness = 1, Color = Color3.fromRGB(255, 70, 70), Visible = false }),
    }
end

local function removeESP(player)
    local objs = espObjects[player]
    if not objs then return end
    for _, d in pairs(objs) do pcall(function() d:Remove() end) end
    espObjects[player] = nil
end

local function hideESP(objs)
    for _, d in pairs(objs) do d.Visible = false end
end

local function updateESP()
    local cam = getCamera()
    if not cam then return end
    local viewport = cam.ViewportSize

    for player, objs in pairs(espObjects) do
        local show = false
        local char, hum, root
        if Config.ESP and isEnemy(player) then
            char, hum, root = getParts(player)
            show = char ~= nil
        end

        local dist, top, bot
        if show then
            dist = (cam.CFrame.Position - root.Position).Magnitude
            if dist > Config.ESPMaxDistance then show = false end
        end
        if show then
            local head = char:FindFirstChild("Head")
            local topWorld = (head and head.Position or (root.Position + Vector3.new(0, 2, 0))) + Vector3.new(0, 0.7, 0)
            top = cam:WorldToViewportPoint(topWorld)
            bot = cam:WorldToViewportPoint(root.Position - Vector3.new(0, 3, 0))
            show = top.Z > 0 and bot.Z > 0
        end

        if not show then
            hideESP(objs)
        else
            local height = math.abs(bot.Y - top.Y)
            local width  = height / 2
            local x = top.X - width / 2
            local y = top.Y

            objs.Box.Visible = Config.ESPBox
            objs.Box.Size = Vector2.new(width, height)
            objs.Box.Position = Vector2.new(x, y)

            objs.Name.Visible = Config.ESPName
            objs.Name.Text = player.DisplayName
            objs.Name.Position = Vector2.new(top.X, y - 16)

            objs.Info.Visible = Config.ESPDistance
            objs.Info.Text = string.format("[%dm]", math.floor(dist))
            objs.Info.Position = Vector2.new(top.X, y + height + 2)

            local frac = math.clamp(hum.Health / math.max(hum.MaxHealth, 1), 0, 1)
            objs.Health.Visible = Config.ESPHealth
            objs.Health.From = Vector2.new(x - 4, y + height)
            objs.Health.To = Vector2.new(x - 4, y + height - height * frac)
            objs.Health.Color = Color3.fromRGB(255 * (1 - frac), 255 * frac, 40)

            objs.Tracer.Visible = Config.ESPTracers
            objs.Tracer.From = Vector2.new(viewport.X / 2, viewport.Y)
            objs.Tracer.To = Vector2.new(top.X, y + height)
        end
    end
end

for _, p in ipairs(Players:GetPlayers()) do createESP(p) end
track(Players.PlayerAdded:Connect(createESP))
track(Players.PlayerRemoving:Connect(removeESP))

---------------------------------------------------------------------
-- FOV circles
---------------------------------------------------------------------
local aimCircle, silentCircle
if hasDrawing then
    aimCircle = newDrawing("Circle", { Thickness = 1, NumSides = 64, Filled = false, Color = Color3.fromRGB(255, 255, 255), Visible = false })
    silentCircle = newDrawing("Circle", { Thickness = 1, NumSides = 64, Filled = false, Color = Color3.fromRGB(90, 140, 255), Visible = false })
end

---------------------------------------------------------------------
-- Fly
---------------------------------------------------------------------
local flyBV, flyBG
local function clearFly()
    if flyBV then flyBV:Destroy(); flyBV = nil end
    if flyBG then flyBG:Destroy(); flyBG = nil end
    local char = LocalPlayer.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if hum then hum.PlatformStand = false end
end

local function updateFly()
    local cam = getCamera()
    local char = LocalPlayer.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    local root = char and char:FindFirstChild("HumanoidRootPart")

    if not (Config.Fly and cam and hum and root and hum.Health > 0) then
        if flyBV or flyBG then clearFly() end
        return
    end

    if not flyBV or flyBV.Parent ~= root then
        clearFly()
        flyBV = Instance.new("BodyVelocity")
        flyBV.MaxForce = Vector3.new(9e9, 9e9, 9e9)
        flyBV.Velocity = Vector3.zero
        flyBV.Parent = root
        flyBG = Instance.new("BodyGyro")
        flyBG.MaxTorque = Vector3.new(9e9, 9e9, 9e9)
        flyBG.P = 9e4
        flyBG.Parent = root
    end
    hum.PlatformStand = true

    local dir = Vector3.zero
    if not UserInputService:GetFocusedTextBox() then
        if UserInputService:IsKeyDown(Enum.KeyCode.W) then dir += cam.CFrame.LookVector end
        if UserInputService:IsKeyDown(Enum.KeyCode.S) then dir -= cam.CFrame.LookVector end
        if UserInputService:IsKeyDown(Enum.KeyCode.D) then dir += cam.CFrame.RightVector end
        if UserInputService:IsKeyDown(Enum.KeyCode.A) then dir -= cam.CFrame.RightVector end
        if UserInputService:IsKeyDown(Enum.KeyCode.Space) then dir += Vector3.yAxis end
        if UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) then dir -= Vector3.yAxis end
    end
    flyBV.Velocity = dir.Magnitude > 0 and dir.Unit * Config.FlySpeed or Vector3.zero
    flyBG.CFrame = cam.CFrame
end

---------------------------------------------------------------------
-- Main loop
---------------------------------------------------------------------
track(RunService.RenderStepped:Connect(function()
    if State.Unloaded then return end
    local cam = getCamera()
    if not cam then return end
    local mousePos = UserInputService:GetMouseLocation()

    -- FOV circles
    if aimCircle then
        aimCircle.Visible = Config.Aimbot and Config.ShowAimFOV
        aimCircle.Radius = Config.AimFOV
        aimCircle.Position = mousePos
        silentCircle.Visible = Config.SilentAim and Config.ShowSilentFOV
        silentCircle.Radius = Config.SilentFOV
        silentCircle.Position = mousePos
    end

    -- Silent aim target refresh
    State.Camera = cam
    State.SilentTarget, State.SilentPos = nil, nil
    if Config.SilentAim and hasHooks and math.random(100) <= Config.SilentHitChance then
        local part = getClosestTarget(Config.SilentFOV, Config.AimPart, Config.SilentWallCheck)
        if part then
            local pos = part.Position
            if Config.SilentPrediction > 0 then
                pos = pos + part.AssemblyLinearVelocity * Config.SilentPrediction
            end
            State.SilentTarget, State.SilentPos = part, pos
        end
    end

    if Config.SilentDebug and os.clock() - State.LastDebug > 2 then
        State.LastDebug = os.clock()
        local parts = {}
        for k, v in pairs(State.Counters) do parts[#parts + 1] = k .. "=" .. v end
        table.sort(parts)
        print(string.format("[Suite] silent aim: target in FOV = %s, redirects so far: %s",
            tostring(State.SilentTarget ~= nil),
            #parts > 0 and table.concat(parts, ", ") or "none"))
    end

    -- Aimbot (hold right mouse button)
    if Config.Aimbot and not UserInputService:GetFocusedTextBox()
        and UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton2) then
        local part = getClosestTarget(Config.AimFOV, Config.AimPart, Config.AimWallCheck)
        if part then
            local goal = CFrame.lookAt(cam.CFrame.Position, part.Position)
            cam.CFrame = cam.CFrame:Lerp(goal, 1 / math.max(Config.AimSmooth, 1))
        end
    end

    updateESP()
end))

track(RunService.Heartbeat:Connect(function()
    if not State.Unloaded then updateFly() end
end))

---------------------------------------------------------------------
-- GUI
---------------------------------------------------------------------
local gui = Instance.new("ScreenGui")
gui.Name = string.format("%08x", math.random(0, 0x7fffffff))
gui.ResetOnSpawn = false
gui.DisplayOrder = 999
gui.IgnoreGuiInset = true

do
    local ok = pcall(function()
        gui.Parent = (gethui and gethui()) or CoreGui
    end)
    if not ok or not gui.Parent then
        gui.Parent = LocalPlayer:WaitForChild("PlayerGui")
    end
end

local BG      = Color3.fromRGB(24, 24, 30)
local BG2     = Color3.fromRGB(36, 36, 46)
local ACCENT  = Color3.fromRGB(90, 140, 255)
local TEXT    = Color3.fromRGB(235, 235, 240)

local main = Instance.new("Frame")
main.Size = UDim2.fromOffset(270, 440)
main.Position = UDim2.fromOffset(60, 60)
main.BackgroundColor3 = BG
main.BorderSizePixel = 0
main.Parent = gui
Instance.new("UICorner", main).CornerRadius = UDim.new(0, 8)

local titleBar = Instance.new("TextLabel")
titleBar.Size = UDim2.new(1, 0, 0, 30)
titleBar.BackgroundColor3 = BG2
titleBar.BorderSizePixel = 0
titleBar.Text = "  Suite v1.4  (RShift)"
titleBar.TextColor3 = TEXT
titleBar.TextXAlignment = Enum.TextXAlignment.Left
titleBar.Font = Enum.Font.GothamBold
titleBar.TextSize = 13
titleBar.Parent = main
Instance.new("UICorner", titleBar).CornerRadius = UDim.new(0, 8)

local list = Instance.new("ScrollingFrame")
list.Position = UDim2.fromOffset(0, 34)
list.Size = UDim2.new(1, 0, 1, -38)
list.BackgroundTransparency = 1
list.BorderSizePixel = 0
list.ScrollBarThickness = 4
list.CanvasSize = UDim2.new()
list.AutomaticCanvasSize = Enum.AutomaticSize.Y
list.Parent = main
local layout = Instance.new("UIListLayout", list)
layout.SortOrder = Enum.SortOrder.LayoutOrder
layout.Padding = UDim.new(0, 4)
layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
Instance.new("UIPadding", list).PaddingTop = UDim.new(0, 2)

-- Minimize button: collapses the menu to its title bar
do
    local FULL_SIZE = main.Size
    local MIN_SIZE = UDim2.fromOffset(270, 30)
    local minimized = false

    local minBtn = Instance.new("TextButton")
    minBtn.Size = UDim2.fromOffset(28, 22)
    minBtn.Position = UDim2.new(1, -34, 0, 4)
    minBtn.AnchorPoint = Vector2.new(0, 0)
    minBtn.BackgroundColor3 = ACCENT
    minBtn.BorderSizePixel = 0
    minBtn.Text = "_"
    minBtn.TextColor3 = Color3.new(1, 1, 1)
    minBtn.Font = Enum.Font.GothamBold
    minBtn.TextSize = 18
    minBtn.ZIndex = 10
    minBtn.Parent = titleBar
    Instance.new("UICorner", minBtn).CornerRadius = UDim.new(0, 5)

    track(minBtn.MouseButton1Click:Connect(function()
        minimized = not minimized
        list.Visible = not minimized
        main.Size = minimized and MIN_SIZE or FULL_SIZE
        minBtn.Text = minimized and "+" or "_"
    end))
end

-- Dragging
do
    local dragging, dragStart, startPos = false, nil, nil
    track(titleBar.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 then
            dragging, dragStart, startPos = true, input.Position, main.Position
        end
    end))
    track(UserInputService.InputChanged:Connect(function(input)
        if dragging and input.UserInputType == Enum.UserInputType.MouseMovement then
            local delta = input.Position - dragStart
            main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X,
                                      startPos.Y.Scale, startPos.Y.Offset + delta.Y)
        end
    end))
    track(UserInputService.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 then dragging = false end
    end))
end

local refreshers = {}

local function addSection(text)
    local l = Instance.new("TextLabel")
    l.Size = UDim2.new(1, -16, 0, 20)
    l.BackgroundTransparency = 1
    l.Text = text
    l.TextColor3 = ACCENT
    l.Font = Enum.Font.GothamBold
    l.TextSize = 12
    l.TextXAlignment = Enum.TextXAlignment.Left
    l.Parent = list
end

local function addToggle(label, key, onChange)
    local b = Instance.new("TextButton")
    b.Size = UDim2.new(1, -16, 0, 26)
    b.BackgroundColor3 = BG2
    b.BorderSizePixel = 0
    b.TextColor3 = TEXT
    b.Font = Enum.Font.Gotham
    b.TextSize = 12
    b.AutoButtonColor = false
    b.Parent = list
    Instance.new("UICorner", b).CornerRadius = UDim.new(0, 5)
    local function refresh()
        b.Text = string.format("%s: %s", label, Config[key] and "ON" or "OFF")
        b.BackgroundColor3 = Config[key] and ACCENT or BG2
    end
    refreshers[key] = refresh
    refresh()
    track(b.MouseButton1Click:Connect(function()
        Config[key] = not Config[key]
        refresh()
        if onChange then onChange(Config[key]) end
    end))
end

local function addSlider(label, key, min, max, step)
    local row = Instance.new("Frame")
    row.Size = UDim2.new(1, -16, 0, 36)
    row.BackgroundColor3 = BG2
    row.BorderSizePixel = 0
    row.Parent = list
    Instance.new("UICorner", row).CornerRadius = UDim.new(0, 5)

    local text = Instance.new("TextLabel")
    text.Size = UDim2.new(1, -8, 0, 16)
    text.Position = UDim2.fromOffset(8, 2)
    text.BackgroundTransparency = 1
    text.TextColor3 = TEXT
    text.Font = Enum.Font.Gotham
    text.TextSize = 12
    text.TextXAlignment = Enum.TextXAlignment.Left
    text.Parent = row

    local bar = Instance.new("TextButton")
    bar.Text = ""
    bar.AutoButtonColor = false
    bar.Size = UDim2.new(1, -16, 0, 8)
    bar.Position = UDim2.fromOffset(8, 22)
    bar.BackgroundColor3 = BG
    bar.BorderSizePixel = 0
    bar.Parent = row
    local fill = Instance.new("Frame")
    fill.BackgroundColor3 = ACCENT
    fill.BorderSizePixel = 0
    fill.Parent = bar

    local function refresh()
        local rel = (Config[key] - min) / (max - min)
        fill.Size = UDim2.new(math.clamp(rel, 0, 1), 0, 1, 0)
        text.Text = string.format("%s: %s", label, tostring(Config[key]))
    end
    refresh()

    local dragging = false
    local function setFromX(x)
        local rel = math.clamp((x - bar.AbsolutePosition.X) / math.max(bar.AbsoluteSize.X, 1), 0, 1)
        local v = min + (max - min) * rel
        Config[key] = math.clamp(tonumber(string.format("%.4g", math.floor(v / step + 0.5) * step)), min, max)
        refresh()
    end
    track(bar.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 then
            dragging = true
            setFromX(input.Position.X)
        end
    end))
    track(UserInputService.InputChanged:Connect(function(input)
        if dragging and input.UserInputType == Enum.UserInputType.MouseMovement then
            setFromX(input.Position.X)
        end
    end))
    track(UserInputService.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 then dragging = false end
    end))
end

local function addButton(label, callback)
    local b = Instance.new("TextButton")
    b.Size = UDim2.new(1, -16, 0, 26)
    b.BackgroundColor3 = BG2
    b.BorderSizePixel = 0
    b.TextColor3 = TEXT
    b.Font = Enum.Font.Gotham
    b.TextSize = 12
    b.Text = label
    b.Parent = list
    Instance.new("UICorner", b).CornerRadius = UDim.new(0, 5)
    track(b.MouseButton1Click:Connect(function() callback(b) end))
    return b
end

-- Menu content
addSection("GENERAL")
addToggle("Team check", "TeamCheck")
local partBtn = addButton("Aim part: " .. Config.AimPart, function(btn)
    Config.AimPart = (Config.AimPart == "Head") and "HumanoidRootPart" or "Head"
    btn.Text = "Aim part: " .. Config.AimPart
end)

addSection("AIMBOT (hold RMB)")
addToggle("Aimbot", "Aimbot")
addToggle("Wall check", "AimWallCheck")
addToggle("Show FOV", "ShowAimFOV")
addSlider("FOV", "AimFOV", 20, 600, 5)
addSlider("Smoothness", "AimSmooth", 1, 30, 1)

addSection("SILENT AIM")
addToggle("Silent aim", "SilentAim", function(on)
    if on and not hasHooks then
        Config.SilentAim = false
        refreshers.SilentAim()
        warn("[Suite] Silent aim unavailable: executor lacks the required hook functions.")
    end
end)
addToggle("Wall check ", "SilentWallCheck")
addToggle("Show FOV ", "ShowSilentFOV")
addSlider("FOV ", "SilentFOV", 20, 800, 5)
addSlider("Hit chance %", "SilentHitChance", 1, 100, 1)
addSlider("Prediction (s)", "SilentPrediction", 0, 0.3, 0.01)
addToggle("Debug log", "SilentDebug")

addSection("ESP")
addToggle("ESP", "ESP")
addToggle("Box", "ESPBox")
addToggle("Name", "ESPName")
addToggle("Health", "ESPHealth")
addToggle("Distance", "ESPDistance")
addToggle("Tracers", "ESPTracers")
addSlider("Max distance", "ESPMaxDistance", 100, 5000, 50)

addSection("FLY (WASD / Space / LCtrl)")
addToggle("Fly", "Fly")
addSlider("Fly speed", "FlySpeed", 10, 300, 5)

addSection("MISC")

---------------------------------------------------------------------
-- Unload
---------------------------------------------------------------------
local function Unload()
    State.Unloaded = true
    Config.SilentAim, Config.Aimbot, Config.Fly, Config.ESP = false, false, false, false
    State.SilentTarget = nil
    for _, c in ipairs(connections) do pcall(function() c:Disconnect() end) end
    table.clear(connections)
    clearFly()
    for player in pairs(espObjects) do removeESP(player) end
    if aimCircle then pcall(function() aimCircle:Remove() end) end
    if silentCircle then pcall(function() silentCircle:Remove() end) end
    gui:Destroy()
    -- The metamethod hooks stay installed but pass every call straight through
    -- because State.Unloaded and Config.SilentAim gate them.
    genv.UniversalSuite = nil
end

addButton("Unload", function() Unload() end)

genv.UniversalSuite = { Unload = Unload, Config = Config }

---------------------------------------------------------------------
-- Keybinds
---------------------------------------------------------------------
track(UserInputService.InputBegan:Connect(function(input, processed)
    if processed or State.Unloaded then return end
    if input.KeyCode == Config.Keys.Menu then
        main.Visible = not main.Visible
    elseif input.KeyCode == Config.Keys.Fly then
        Config.Fly = not Config.Fly
        if refreshers.Fly then refreshers.Fly() end
    end
end))

print("[Suite] v1.4 loaded. RightShift toggles the menu.")
