-- main1.lua (klv1 — bản thử nghiệm ghép kl_app.lua + kl_farm.lua)
-- KHÔNG sửa/xoá kl_app.lua hoặc kl_farm.lua. Chạy trên Delta/executor.
-- queue_on_teleport tự chạy lại đúng file main1.lua.

if not game:IsLoaded() then game.Loaded:Wait() end

local APP_KEY = tostring(_G.APP_KEY or (type(getgenv) == "function" and getgenv().APP_KEY) or "")

local function getHWID()
    if type(gethwid) == "function" then
        local ok, id = pcall(gethwid)
        if ok and type(id) == "string" and id ~= "" then return id end
    end
    local ok, cid = pcall(function() return game:GetService("RbxAnalyticsService"):GetClientId() end)
    if ok and type(cid) == "string" and cid ~= "" then return cid end
    return ""
end

local CONFIG = {
    version = "klv1",
    -- ===== APP / HOP (theo kl_app.lua) =====
    -- URL của app. Khi deploy Boss Tracker lên Render (web_server.py, gói Free):
    --   đổi 2 dòng dưới thành link Render của bạn:
    --     reportUrl  = "https://<ten-app-cua-ban>.onrender.com/report",
    --     commandUrl = "https://<ten-app-cua-ban>.onrender.com/command",
    --   (giữ nguyên APP_KEY ở trên = biến môi trường APP_KEY trên Render).
    --   Để chạy với app desktop + Tailscale như cũ thì giữ nguyên 2 dòng này.
    reportUrl = "https://desktop-sckcetk.tail00ba40.ts.net/report",
    commandUrl = "https://desktop-sckcetk.tail00ba40.ts.net/command",
    pollEvery = 2,
    retryEvery = 15,
    reportEvery = 20,
    connTimeout = 10, -- chấm XANH nếu kết nối app trong 10s, ĐỎ nếu quá 10s
    nextStage = { SK1 = "SK2", SK2 = "SK3", SK3 = "Hydra", Hydra = "SK1" },
    scriptName = "main1.lua",
    stateFile = "KLInfo/auto.json",
    ageWindows = { { 3300, 3480 }, { 6900, 7200 }, { 10680, 10920 }, { 14280, 14700 } },
    stayUnder = 300,
    priorityStayUnder = 900,
    appDueWindowMs = 300000,
    appDueGraceMs = 300000,
    noAccChestGraceMs = 2 * 60 * 1000,
    appStaleSeconds = 30,
    afterDeath = 90, -- boss chết: xong rương & trái thì hop, quá 90s thì hop
    hopDelay = 3,
    hopDelayOk = 2,
    recentSeconds = 900,
    priorityCooldown = 60,
    teleportTimeout = 25,
    finName = "Sea King's Fin",
    stageByNumber = { I = "SK1", II = "SK2", III = "SK3" },
    statusBoss = "boss",
    statusWaiting = "waiting",
    placeId = 6381829480,
    placeVersion = 507,
    serverCreatedAttribute = "ServerCreatedAt",
    hydraNextAttribute = "Hydra",
    countdowns = {
        { "SeaMonsterSpawnText", "Sea King / Hydra" },
        { "GhostShipSpawnText", "Ghost Ship" },
    },
    bossFolder = "SeaMonster",
    bossNames = { SeaKing = true, HydraSeaKing = true },
    hydraLastPhase = "Hydra Body",
    islandPrefix = "Legacy Island",
    hydraIsland = "Sea King Lava",
    coinRadius = 30,
    maxLines = 4000,
    listRequest = "GetServerLists",
    listGap = 30,
    autoPlay = true, -- tự nhấn nút PLAY khi mở script lúc vào game

    -- ===== FARM / ĐÁNH BOSS (theo kl_farm.lua) =====
    minBossMaxHealth = 100000,
    farmBossMatch = { "seaking", "hydra" },
    minY = nil,
    m1Mode = "both", -- "both" | "click" | "activate"
    equipDelay = 0.3,
    clickInterval = 0.25,
    skillInterval = 0.6,
    kenKey = "Y", -- phím bật Haki Quan Sát
    hoverBack = 10,
    chestRadius = 1500,
    chestWindow = 300,
    islandNames = { "legacy", "seaking", "hydra", "lava" },
    scanInterval = 0.8,
    store = {
        fruitMatch = { "fruit" },
        buttonText = { "store", "collect" },
        maxTries = 2,
        retryDelay = 3,
        skipSeconds = 1800, -- trái reset rồi vẫn còn thì bỏ qua 30 phút
        clickBlockSeconds = 5,
    },
    weaponMatch = {
        Melee = { "combat", "blackleg", "rokushiki", "superhuman", "deathstep", "fishmankarate" },
        Sword = { "sword", "saber", "blade", "cutlass", "katana", "bisento", "trident", "shark" },
        Fruit = {},
    },
}

local KEY_ORDER = { "Z", "X", "C", "V", "B" }

local Services = {
    Players = game:GetService("Players"),
    ReplicatedStorage = game:GetService("ReplicatedStorage"),
    HttpService = game:GetService("HttpService"),
    UserInputService = game:GetService("UserInputService"),
    RunService = game:GetService("RunService"),
    TeleportService = game:GetService("TeleportService"),
}
local LP = Services.Players.LocalPlayer
local PlayerGui = LP:WaitForChild("PlayerGui")
local okVim, VIM = pcall(function() return game:GetService("VirtualInputManager") end)
local send = request or http_request or (http and http.request) or (syn and syn.request)

-- ===== VÒNG ĐỜI SCRIPT =====
local globals = getgenv and getgenv() or _G
local runToken = {}
local alive = true
local connections = {}

local function isAlive()
    return alive and globals.KLAllRun == runToken
end

if globals.KLAllClose then pcall(globals.KLAllClose) end
if globals.KLInfoClose then pcall(globals.KLInfoClose) end
if globals.KLFarmStop then pcall(globals.KLFarmStop) end
globals.KLAllRun = runToken

pcall(function()
    local roots = { PlayerGui }
    if gethui then table.insert(roots, gethui()) end
    pcall(function() table.insert(roots, game:GetService("CoreGui")) end)
    for _, root in ipairs(roots) do
        for _, name in ipairs({ "KLAllGui", "KLInfoGui", "KLFarm" }) do
            local old = root:FindFirstChild(name)
            if old then old:Destroy() end
        end
    end
end)

local function connect(signal, callback)
    table.insert(connections, signal:Connect(function(...)
        local ok, err = pcall(callback, ...)
        if not ok then warn("[klv1] " .. tostring(err)) end
    end))
end

-- ===== TRẠNG THÁI CHUNG (gộp vào bảng để tránh quá 200 biến local) =====
local State = {
    logText = "Sẵn sàng",
    logIsErr = false,
    bossName = "Chưa có boss",
    bossTime = "--",
    lastAppOkAt = 0, -- os.clock() lần cuối kết nối app thành công (/report hoặc /command)
    lastErrAt = 0,
    lastErrMsg = nil,
    -- app/world
    lines = {},
    runFile = "KLInfo/log_" .. os.time() .. ".txt",
    baseline = nil,
    bosses = {},
    island = nil,
    islandSawSpawn = false,
    gateStart = {},
    gateChanged = 0,
    chest = nil,
    chestReward = nil,
    recentDrops = {},
    lastWave = nil,
    lastLogged = {},
    reportNote = "chưa gửi",
    reportFailed = false,
    -- hop
    hopNote = "tắt",
    hopBusy = false,
    teleportFailed = nil,
    queued = false,
    floodedWait = 0,
    hopWaitNow = CONFIG.hopDelay,
    lastCommandId = nil,
    pendingCmd = nil, -- lệnh hop tay từ app bị hoãn khi đang bận đánh/rương/trái
    appServers = {},
    appRecvAt = nil,
    appNowMs = nil,
    -- farm
    storing = false,
    resetting = false,
    resetTool = nil,
    clickBlockedUntil = 0,
    floorY = CONFIG.minY,
    topPart = nil,
    weaponIndex = 1,
    weaponSince = 0,
    equippedAt = 0,
    moving = false,
    scanning = true,
    scanStartedAt = 0,
    target = nil,
    lastPos = nil,
    lastRatio = nil,
    deathPos = nil,
    deathTime = nil,
    chestGoal = nil,
    lastScan = 0,
    lastClick = 0,
    lastSkill = 0,
    lastUse = 0,
    skillIndex = 0,
    kenChar = nil,
    kenReadyAt = 0,
    kenNeedOnSpawn = false,
    bossDiedAt = nil,
    sawBoss = false,
    zeroSince = nil,
    arrived = os.clock(),
}

-- ===== LƯU CẤU HÌNH (ON/OFF + cài đặt đánh boss + hop state) =====
local function defaultWeapons()
    return {
        { Kind = "Melee", Use = true, Name = nil, M1 = true,
            Skills = { Z = true, X = true, C = true, V = true, B = false } },
        { Kind = "Sword", Use = true, Name = nil, M1 = true,
            Skills = { Z = true, X = true, C = false, V = false, B = false } },
        { Kind = "Fruit", Use = true, Name = nil, M1 = true,
            Skills = { Z = true, X = true, C = true, V = true, B = true } },
    }
end

local Saved = {
    autoHop = false, -- dùng chung làm nút ON/OFF tổng
    recent = {},
    stages = {},
    done = {},
    hopDelay = CONFIG.hopDelay,
    priority = nil,
    skipFruit = {}, -- tên trái không cất được, reset vẫn còn
    farm = {
        storeFruit = true,
        autoKen = true,
        switchInterval = 4,
        hoverHeight = 35,
        weapons = defaultWeapons(),
    },
}

local Util = {}
local App = {}
local Farm = {}
local UI = {}

-- ===== TIỆN ÍCH CHUNG =====
do
    function Util.norm(s)
        return (string.lower(tostring(s or "")):gsub("[%s_%-']", ""))
    end

    function Util.matches(name, list)
        if not list then return false end
        local n = Util.norm(name)
        for _, pattern in ipairs(list) do
            if string.find(n, pattern, 1, true) then return true end
        end
        return false
    end

    function Util.chainHas(inst, list)
        local cur = inst
        while cur and cur ~= workspace do
            if Util.matches(cur.Name, list) then return true end
            cur = cur.Parent
        end
        return false
    end

    function Util.child(root, ...)
        for _, name in ipairs({ ... }) do
            root = root and root:FindFirstChild(name)
        end
        return root
    end

    function Util.formatClock(seconds)
        seconds = math.max(0, math.floor(seconds))
        return string.format("%02d:%02d:%02d", seconds // 3600, seconds // 60 % 60, seconds % 60)
    end

    -- Định dạng ngắn kiểu ảnh: 15p21s, 1h02p05s, 45s
    function Util.formatShort(seconds)
        if type(seconds) ~= "number" then return "--" end
        seconds = math.max(0, math.floor(seconds))
        local h = seconds // 3600
        local m = (seconds % 3600) // 60
        local s = seconds % 60
        if h > 0 then return string.format("%dh%02dp%02ds", h, m, s) end
        if m > 0 then return string.format("%dp%02ds", m, s) end
        return string.format("%ds", s)
    end

    function Util.clockSeconds(text)
        if type(text) ~= "string" then return nil end
        local h, m, sec = string.match(text, "^(%d+):(%d+):(%d+)$")
        if not h then return nil end
        return tonumber(h) * 3600 + tonumber(m) * 60 + tonumber(sec)
    end

    function Util.setLog(text, isErr)
        State.logText = tostring(text)
        State.logIsErr = isErr == true
        if UI.refreshLog then UI.refreshLog() end
    end

    function Util.log(text)
        if #State.lines >= CONFIG.maxLines then table.remove(State.lines, 1) end
        table.insert(State.lines, os.date("!%H:%M:%S") .. " " .. string.sub((string.gsub(tostring(text), "[\r\n]+", " ")), 1, 500))
    end

    function Util.saveLog()
        if not writefile then return false end
        local ok = pcall(function()
            if makefolder and not (isfolder and isfolder("KLInfo")) then makefolder("KLInfo") end
            writefile(State.runFile, table.concat(State.lines, "\n"))
        end)
        return ok
    end

    function Util.loadState()
        if not (isfile and readfile and isfile(CONFIG.stateFile)) then return end
        local ok, decoded = pcall(function() return Services.HttpService:JSONDecode(readfile(CONFIG.stateFile)) end)
        if not ok or type(decoded) ~= "table" then return end
        Saved.autoHop = decoded.autoHop == true
        for jobId, at in pairs(type(decoded.recent) == "table" and decoded.recent or {}) do
            if type(at) == "number" and os.time() - at < CONFIG.recentSeconds then Saved.recent[jobId] = at end
        end
        for jobId, at in pairs(type(decoded.done) == "table" and decoded.done or {}) do
            if type(at) == "number" and os.time() - at < CONFIG.recentSeconds then Saved.done[jobId] = at end
        end
        for jobId, entry in pairs(type(decoded.stages) == "table" and decoded.stages or {}) do
            if type(entry) == "table" and type(entry.at) == "number" and os.time() - entry.at < 86400 then
                Saved.stages[jobId] = entry
            end
        end
        if decoded.hopDelay == CONFIG.hopDelayOk or decoded.hopDelay == CONFIG.hopDelay then
            Saved.hopDelay = decoded.hopDelay
        end
        for name, at in pairs(type(decoded.skipFruit) == "table" and decoded.skipFruit or {}) do
            if type(at) == "number" and os.time() - at < CONFIG.store.skipSeconds then Saved.skipFruit[name] = at end
        end
        local pref = decoded.priority
        if type(pref) == "table" and type(pref.jobId) == "string" and pref.jobId ~= "" then
            Saved.priority = {
                jobId = pref.jobId,
                name = type(pref.name) == "string" and pref.name or "",
                at = type(pref.at) == "number" and pref.at or os.time(),
            }
        end
        if type(decoded.farm) == "table" then
            local f = decoded.farm
            if type(f.storeFruit) == "boolean" then Saved.farm.storeFruit = f.storeFruit end
            if type(f.autoKen) == "boolean" then Saved.farm.autoKen = f.autoKen end
            if type(f.switchInterval) == "number" then
                Saved.farm.switchInterval = math.clamp(f.switchInterval, 1, 30)
            end
            if type(f.hoverHeight) == "number" then
                Saved.farm.hoverHeight = math.clamp(f.hoverHeight, 5, 120)
            end
            if type(f.weapons) == "table" then
                for _, def in ipairs(Saved.farm.weapons) do
                    for _, savedW in ipairs(f.weapons) do
                        if type(savedW) == "table" and savedW.Kind == def.Kind then
                            if type(savedW.Use) == "boolean" then def.Use = savedW.Use end
                            if type(savedW.M1) == "boolean" then def.M1 = savedW.M1 end
                            if type(savedW.Name) == "string" and savedW.Name ~= "" then
                                def.Name = savedW.Name
                            elseif savedW.Name == nil then
                                def.Name = nil
                            end
                            if type(savedW.Skills) == "table" then
                                for _, k in ipairs(KEY_ORDER) do
                                    if type(savedW.Skills[k]) == "boolean" then def.Skills[k] = savedW.Skills[k] end
                                end
                            end
                        end
                    end
                end
            end
        end
        State.hopWaitNow = Saved.hopDelay == CONFIG.hopDelayOk and CONFIG.hopDelayOk or CONFIG.hopDelay
    end

    function Util.saveState()
        if not writefile then return false end
        local ok, err = pcall(function()
            if makefolder and not (isfolder and isfolder("KLInfo")) then makefolder("KLInfo") end
            writefile(CONFIG.stateFile, Services.HttpService:JSONEncode(Saved))
        end)
        if not ok then Util.setLog("Lỗi lưu: " .. tostring(err), true) end
        return ok
    end

    function Util.markAppOk()
        State.lastAppOkAt = os.clock()
        if UI.refreshDot then UI.refreshDot() end
    end
end

Util.loadState()

-- ===== KHỐI APP / DÒ BOSS / ĐẢO / RƯƠNG / HOP (theo kl_app.lua) =====
do
    function App.findIsland()
        local islands = workspace:FindFirstChild("Island")
        if not islands then return nil end
        for _, item in ipairs(islands:GetChildren()) do
            if item.Name == CONFIG.hydraIsland or string.sub(item.Name, 1, #CONFIG.islandPrefix) == CONFIG.islandPrefix then
                return item
            end
        end
        return nil
    end

    function App.statValue(name)
        local stats = LP:FindFirstChild("PlayerStats")
        local value = stats and stats:FindFirstChild(name)
        return value and value.Value
    end

    function App.readFin()
        local material = App.statValue("Material")
        if type(material) ~= "string" then return nil end
        local ok, decoded = pcall(Services.HttpService.JSONDecode, Services.HttpService, material)
        if not ok or type(decoded) ~= "table" then return nil end
        return tonumber(decoded[CONFIG.finName] or 0)
    end

    function App.owned()
        local stats = LP:FindFirstChild("PlayerStats")
        if not stats then return nil end
        local result = {}
        for _, name in ipairs({ "beli", "Gem" }) do
            local value = stats:FindFirstChild(name)
            if not value then return nil end
            result[name] = value.Value
        end
        local material = stats:FindFirstChild("Material")
        if not material then return nil end
        local ok, decoded = pcall(Services.HttpService.JSONDecode, Services.HttpService, material.Value)
        if not ok or type(decoded) ~= "table" then return nil end
        for key, count in pairs(decoded) do result[key] = tonumber(count) end
        return result
    end

    function App.readBoss()
        local folder = workspace:FindFirstChild(CONFIG.bossFolder)
        if not folder then return nil end
        for _, model in ipairs(folder:GetChildren()) do
            local humanoid = model:FindFirstChildOfClass("Humanoid")
            if CONFIG.bossNames[model.Name] and humanoid and (humanoid.Health > 0
                or (model.Name == "HydraSeaKing" and model:GetAttribute("CustomName") ~= CONFIG.hydraLastPhase)) then
                return true
            end
        end
        return false
    end

    function App.findBossModel()
        local folder = workspace:FindFirstChild(CONFIG.bossFolder)
        if not folder then return nil end
        for _, model in ipairs(folder:GetChildren()) do
            local humanoid = model:FindFirstChildOfClass("Humanoid")
            if CONFIG.bossNames[model.Name] and humanoid and (humanoid.Health > 0
                or (model.Name == "HydraSeaKing" and model:GetAttribute("CustomName") ~= CONFIG.hydraLastPhase)) then
                return model
            end
        end
        return nil
    end

    function App.readStage()
        local here = App.findIsland()
        if here then
            local stage
            if here.Name == CONFIG.hydraIsland then
                stage = "Hydra"
            else
                local number = Util.child(here, "ClockTime", "SurfaceGui", "Number")
                local text = number and string.gsub(number.Text, "%s+", "")
                stage = text and CONFIG.stageByNumber[text]
            end
            if stage then
                local entry = Saved.stages[game.JobId]
                if not entry or entry.stage ~= stage then
                    Saved.stages[game.JobId] = { stage = stage, at = os.time() }
                    Util.saveState()
                end
            end
            return stage
        end
        if Services.ReplicatedStorage:GetAttribute(CONFIG.hydraNextAttribute) == true then return "Hydra" end
        local entry = Saved.stages[game.JobId]
        return entry and CONFIG.nextStage[entry.stage]
    end

    function App.findChestModel()
        if not State.island then return nil end
        local spawner = State.island:FindFirstChild("ChestSpawner")
        for _, root in ipairs({ State.island, spawner }) do
            if root then
                for _, item in ipairs(root:GetChildren()) do
                    if item:IsA("Model") and string.sub(item.Name, -5) == "Chest" then return item end
                end
            end
        end
        return nil
    end

    function App.updateWorld()
        local folder = workspace:FindFirstChild(CONFIG.bossFolder)
        if folder then
            for _, model in ipairs(folder:GetChildren()) do
                local humanoid = model:FindFirstChildOfClass("Humanoid")
                if CONFIG.bossNames[model.Name] and humanoid and humanoid.Health > 0 and not State.bosses[model] then
                    State.bosses[model] = { humanoid = humanoid, name = model.Name, hp = humanoid.Health, max = humanoid.MaxHealth }
                    Util.log("BOSS " .. model.Name .. " max=" .. humanoid.MaxHealth)
                end
            end
        end
        for model, info in pairs(State.bosses) do
            local present = model:IsDescendantOf(workspace)
            if present then
                info.hp, info.max = info.humanoid.Health, info.humanoid.MaxHealth
                info.name = model:GetAttribute("CustomName") or model.Name
            end
            local lastPhase = model.Name ~= "HydraSeaKing" or info.name == CONFIG.hydraLastPhase
            if not info.goneAt and (not present or (info.hp <= 0 and lastPhase)) then
                info.goneAt = os.clock()
                info.result = info.hp <= 0 and "đã chết" or "đã biến mất"
                Util.log("BOSS " .. info.name .. " " .. info.result)
            end
            if info.goneAt and os.clock() - info.goneAt > 600 then
                State.bosses[model] = nil
            end
        end

        local found = App.findIsland()
        if found ~= State.island then
            if State.island then Util.log("ISLAND removed") end
            State.island, State.gateStart, State.gateChanged, State.chest = found, {}, 0, nil
            if found then
                State.baseline, State.chestReward = App.owned(), nil
                Util.log("ISLAND " .. found.Name)
            end
        end
        if State.island then
            local isHydra = State.island.Name == CONFIG.hydraIsland
            local number = Util.child(State.island, "ClockTime", "SurfaceGui", "Number")
            local wave = isHydra and "Hydra" or (number and number.Text) or nil
            if wave then State.lastWave = wave end
            local model = App.findChestModel()
            if model and (not State.chest or State.chest.model ~= model) then
                local okP, pivot = pcall(function() return model:GetPivot().Position end)
                if okP then
                    State.chest = { model = model, since = os.clock(), position = pivot }
                    Util.log("CHEST appear " .. model.Name)
                end
            elseif State.chest and not State.chest.goneAt and not State.chest.model:IsDescendantOf(workspace) then
                State.chest.goneAt = os.clock()
                Util.log("CHEST gone after " .. Util.formatClock(State.chest.goneAt - State.chest.since))
            end
        else
            State.islandSawSpawn = true
        end

        -- Cập nhật dòng boss trên GUI (tên bên trái, thời gian bên phải)
        local liveBoss = App.findBossModel()
        local rawTime = Services.ReplicatedStorage:GetAttribute("SeaMonsterSpawnText")
        local seconds = Util.clockSeconds(rawTime)
        local stage = App.readStage()
        if liveBoss then
            local bName = liveBoss:GetAttribute("CustomName") or liveBoss.Name
            if bName == "SeaKing" then bName = "Seaking" elseif bName == "HydraSeaKing" then bName = "Hydra" end
            State.bossName = bName
            local hum = liveBoss:FindFirstChildOfClass("Humanoid")
            if hum and hum.MaxHealth > 0 then
                State.bossTime = string.format("%.0f%%", math.max(0, hum.Health) / hum.MaxHealth * 100)
            else
                State.bossTime = "ĐANG RA"
            end
        else
            if stage == "Hydra" then
                State.bossName = "Hydra"
            elseif stage == "SK1" or stage == "SK2" or stage == "SK3" then
                State.bossName = "Seaking (" .. stage .. ")"
            else
                State.bossName = "Seaking"
            end
            if seconds and seconds > 0 then
                State.bossTime = Util.formatShort(seconds)
            elseif rawTime == "UNLEASHED" or seconds == 0 then
                State.bossTime = "SẮP RA"
            else
                State.bossTime = "--"
            end
        end
    end

    -- PopupEvent để biết chắc đã nhận rương (theo kl_app.lua)
    local popup = Util.child(Services.ReplicatedStorage, "Chest", "Remotes", "Events", "PopupEvent")
    if popup then
        connect(popup.OnClientEvent, function(kind, data)
            if kind == "ToolDrop" and type(data) == "string" then
                table.insert(State.recentDrops, { at = os.clock(), text = data })
                Util.log("POPUP " .. data)
            elseif type(data) ~= "table" then
                return
            elseif kind == "AddMaterial" then
                local txt = tostring(data.MaterialName) .. " +" .. tostring(data.Amount)
                table.insert(State.recentDrops, { at = os.clock(), text = txt })
                Util.log("POPUP " .. txt)
            elseif kind == "AddTitle" then
                table.insert(State.recentDrops, { at = os.clock(), text = "Title " .. tostring(data.Title) })
            elseif kind == "StatsPopup" then
                if State.chest and typeof(data.CoinPos) == "Vector3"
                    and (data.CoinPos - State.chest.position).Magnitude <= CONFIG.coinRadius then
                    local parts = { "Beli +" .. tostring(data.Beli or 0), "Gem +" .. tostring(data.Gem or 0) }
                    for _, drop in ipairs(State.recentDrops) do
                        if os.clock() - drop.at < 3 then table.insert(parts, drop.text) end
                    end
                    State.chestReward = table.concat(parts, ", ")
                    State.chest.rewardedAt = os.clock()
                    State.chest.rewardPos = data.CoinPos
                    State.chestGoal = nil
                    Util.log("CHEST REWARD " .. State.chestReward)
                    Util.setLog("Đã nhận rương: " .. State.chestReward)
                end
            end
        end)
    end

    function App.buildReport()
        local data = { acc = LP.Name, jobId = game.JobId, online = true, key = APP_KEY, hwid = getHWID() }
        data.level = App.statValue("lvl")
        data.gem = App.statValue("Gem")
        data.fin = App.readFin()
        local created = Services.ReplicatedStorage:GetAttribute(CONFIG.serverCreatedAttribute)
        if type(created) == "number" and created > 1e9 then
            local age = math.floor(workspace:GetServerTimeNow() - created)
            if age >= 0 then data.serverAge = age end
        end
        data.stage = App.readStage() or ""
        data.boss = App.readBoss()
        local seconds = Util.clockSeconds(Services.ReplicatedStorage:GetAttribute("SeaMonsterSpawnText"))
        if data.boss then
            data.status, data.timeLeft = CONFIG.statusBoss, 0
        elseif seconds and seconds > 0 then
            data.status, data.timeLeft = CONFIG.statusWaiting, seconds
        elseif App.findIsland() then
            for _, info in pairs(State.bosses) do
                if info.goneAt then data.status = CONFIG.statusWaiting end
            end
        end
        return data
    end

    function App.sendReport()
        if APP_KEY == "" or not send then
            State.reportNote = "thiếu key/request"
            return false
        end
        local ok, response = pcall(function()
            return send({
                Url = CONFIG.reportUrl, Method = "POST",
                Headers = { ["Content-Type"] = "application/json" },
                Body = Services.HttpService:JSONEncode(App.buildReport()),
            })
        end)
        if not isAlive() then return false end
        if not ok then
            State.reportNote = "lỗi gửi"
            State.reportFailed = true
            return false
        end
        local code = type(response) == "table" and response.StatusCode
        if type(code) ~= "number" or code < 200 or code > 299 then
            State.reportNote = "HTTP " .. tostring(code)
            State.reportFailed = true
            return false
        end
        State.reportFailed = false
        State.reportNote = "ok " .. os.date("%H:%M:%S")
        Util.markAppOk()
        return true
    end

    function App.appClear()
        State.appServers, State.appRecvAt, State.appNowMs = {}, nil, nil
    end

    function App.appUpdate(data)
        if type(data) ~= "table" or type(data.servers) ~= "table" then
            App.appClear()
            return
        end
        local list = {}
        for _, s in ipairs(data.servers) do
            if type(s) == "table" and type(s.jobId) == "string" and s.jobId ~= "" then
                local name = type(s.name) == "string" and s.name ~= "" and s.name or ("SV " .. string.upper(string.sub(s.jobId, 1, 4)))
                table.insert(list, {
                    jobId = s.jobId, name = name,
                    endsAt = type(s.endsAt) == "number" and s.endsAt or nil,
                    startedAt = type(s.startedAt) == "number" and s.startedAt or nil,
                    remaining = type(s.remainingMs) == "number" and s.remainingMs or nil,
                    boss = s.boss == true,
                    stage = type(s.stage) == "string" and s.stage or "",
                    hasAcc = s.hasAcc == true,
                    extraGraceMs = type(s.extraGraceMs) == "number" and s.extraGraceMs or nil,
                    effectiveEndsAt = type(s.effectiveEndsAt) == "number" and s.effectiveEndsAt or nil,
                    effectiveRemainingMs = type(s.effectiveRemainingMs) == "number" and s.effectiveRemainingMs or nil,
                })
            end
        end
        State.appServers = list
        State.appNowMs = type(data.now) == "number" and data.now or nil
        State.appRecvAt = os.clock()
    end

    function App.appList()
        if not State.appRecvAt or os.clock() - State.appRecvAt > CONFIG.appStaleSeconds then return {} end
        return State.appServers
    end

    function App.effectiveEndsAt(s)
        if type(s.effectiveEndsAt) == "number" then return s.effectiveEndsAt end
        if type(s.endsAt) ~= "number" then return nil end
        return s.endsAt + ((s.hasAcc == false) and CONFIG.noAccChestGraceMs or 0)
    end

    function App.dueGracePastMs(s)
        if type(s.effectiveEndsAt) == "number" then
            return (s.hasAcc == false) and 0 or CONFIG.appDueGraceMs
        end
        return CONFIG.appDueGraceMs
    end

    function App.serverDue(s)
        if not s or s.boss then return true end
        local now = (State.appRecvAt and type(State.appNowMs) == "number")
            and (State.appNowMs + (os.clock() - State.appRecvAt) * 1000) or nil
        local eff = App.effectiveEndsAt(s)
        if not now or not eff or type(s.endsAt) ~= "number" then return true end
        return (s.endsAt - now) <= CONFIG.appDueWindowMs and (eff - now) >= -App.dueGracePastMs(s)
    end

    function App.appFind(jobId)
        for _, s in ipairs(App.appList()) do
            if s.jobId == jobId then return s end
        end
        return nil
    end

    function App.appJobSet()
        local set = {}
        for _, s in ipairs(App.appList()) do set[s.jobId] = true end
        return set
    end

    function App.pollCommand(extra)
        if not send then return nil end
        local body = { acc = LP.Name, key = APP_KEY, hwid = getHWID() }
        if type(extra) == "table" then
            for k, v in pairs(extra) do body[k] = v end
        end
        local ok, response = pcall(function()
            return send({
                Url = CONFIG.commandUrl, Method = "POST",
                Headers = { ["Content-Type"] = "application/json" },
                Body = Services.HttpService:JSONEncode(body),
            })
        end)
        if not ok or type(response) ~= "table" then return nil end
        local code = response.StatusCode
        if type(code) ~= "number" or code < 200 or code > 299 then return nil end
        local ok2, data = pcall(Services.HttpService.JSONDecode, Services.HttpService, response.Body)
        if not ok2 or type(data) ~= "table" then return nil end
        Util.markAppOk()
        return data
    end

    local function inWindow(age)
        for _, w in ipairs(CONFIG.ageWindows) do
            if age >= w[1] and age <= w[2] then return true end
        end
        return false
    end

    local function gameList()
        local done, result = false, nil
        task.spawn(function()
            local ok, list = pcall(function()
                local network = require(Services.ReplicatedStorage.Chest.Assets.Modules.Network)
                return (network:InvokeServer(CONFIG.listRequest, nil))
            end)
            done, result = true, ok and type(list) == "table" and list or nil
        end)
        local started = os.clock()
        while isAlive() and not done and os.clock() - started < 15 do task.wait(0.5) end
        return result
    end

    local function publicList()
        if not send then return nil end
        local ok, result = pcall(function()
            local res = send({
                Method = "GET",
                Url = "https://games.roblox.com/v1/games/" .. game.PlaceId .. "/servers/Public?sortOrder=Asc&limit=100",
            })
            if res.StatusCode ~= 200 then error("HTTP " .. tostring(res.StatusCode)) end
            return Services.HttpService:JSONDecode(res.Body).data
        end)
        return ok and type(result) == "table" and result or nil
    end

    local function usable(jobId, count, maximum, blocked)
        return type(jobId) == "string" and jobId ~= game.JobId and not Saved.recent[jobId]
            and not (blocked and blocked[jobId])
            and (count or 0) < (maximum or Services.Players.MaxPlayers)
    end

    function App.nextTarget()
        local found, any = {}, {}
        local blocked = App.appJobSet()
        local list = gameList()
        if list then
            for _, entry in ipairs(list) do
                if type(entry) == "table" and type(entry.CreatedAt) == "number"
                    and (entry.PlaceId or game.PlaceId) == game.PlaceId
                    and usable(entry.JobId, entry.PlayerCount, entry.MaxPlayers, blocked) then
                    local t = { jobId = entry.JobId, placeId = entry.PlaceId or game.PlaceId }
                    table.insert(any, t)
                    if inWindow(workspace:GetServerTimeNow() - entry.CreatedAt) then table.insert(found, t) end
                end
            end
        else
            for _, entry in ipairs(publicList() or {}) do
                if usable(entry.id, entry.playing, entry.maxPlayers, blocked) then
                    local t = { jobId = entry.id, placeId = game.PlaceId }
                    table.insert(any, t)
                    table.insert(found, t)
                end
            end
        end
        if #found > 0 then return found[math.random(#found)] end
        if #any > 0 then return any[math.random(#any)], "random" end
        return nil, list and "chưa có server đúng tuổi" or "không lấy được server"
    end

    function App.pause(seconds, text)
        for left = seconds, 1, -1 do
            if not isAlive() or not Saved.autoHop or Farm.isBusy() then return false end
            State.hopNote = text .. " (" .. left .. "s)"
            Util.setLog(State.hopNote)
            task.wait(1)
        end
        return isAlive() and Saved.autoHop and not Farm.isBusy()
    end

    function App.setHopWait(seconds)
        State.hopWaitNow = seconds
        if Saved.hopDelay ~= seconds then
            Saved.hopDelay = seconds
            Util.saveState()
        end
    end

    function App.teleport(placeId, jobId, header, label, mustSave, undoOnFail)
        local prevTarget, prevOld = Saved.recent[jobId], Saved.recent[game.JobId]
        Saved.recent[jobId] = os.time()
        Saved.recent[game.JobId] = os.time()
        if not Util.saveState() and mustSave then
            return "không lưu được file, chưa hop", true
        end
        local queue = queue_on_teleport or queueonteleport
        if queue and not State.queued then
            pcall(queue, string.format('loadstring(readfile("%s"))()', CONFIG.scriptName))
            State.queued = true
        end
        State.teleportFailed = nil
        State.hopNote = label
        Util.setLog(label)
        if header then Util.log(header) end
        Util.saveLog()
        local ok, err = pcall(Services.TeleportService.TeleportToPlaceInstance, Services.TeleportService, placeId, jobId, LP)
        if not ok then State.teleportFailed = tostring(err) end
        local started = os.clock()
        while isAlive() and not State.teleportFailed and os.clock() - started < CONFIG.teleportTimeout do
            task.wait(1)
        end
        if State.teleportFailed and (undoOnFail or string.find(State.teleportFailed, "Flooded")) then
            Saved.recent[jobId] = prevTarget
            Saved.recent[game.JobId] = prevOld
            Util.saveState()
        end
        return State.teleportFailed
    end

    function App.hopPriorityQueue()
        if State.hopBusy or Farm.isBusy() then return "stop" end
        State.hopBusy = true
        local wanted, pending, tried = true, nil, {}
        local startedAt, lastOkAt = os.clock(), os.clock()
        local result = "empty"
        while isAlive() and Saved.autoHop and not App.readBoss() and not Farm.isBusy() do
            local extra = {}
            if wanted then extra.hopWant = true end
            if pending then extra.hopResult = pending end
            local data
            if next(extra) then data = App.pollCommand(extra) end
            if type(data) == "table" and data.ok == true then
                App.appUpdate(data)
                lastOkAt = os.clock()
                pending = nil
                local waitMs = type(data.hopWait) == "number" and data.hopWait or 0
                if data.hopEmpty == true then
                    result = "empty"
                    break
                elseif waitMs > 0 then
                    task.wait(math.min(waitMs, 3000) / 1000)
                    wanted = true
                elseif type(data.hop) == "table" and type(data.hop.jobId) == "string" then
                    local it = data.hop
                    local jobId = it.jobId
                    local name = type(it.serverName) == "string" and it.serverName or ""
                    local id = type(it.id) == "string" and it.id or ""
                    local skip
                    if jobId == "" or jobId == game.JobId then
                        skip = "đang ở server đó"
                    elseif tried[id] then
                        skip = "đã thử"
                    elseif Saved.recent[jobId] and os.time() - Saved.recent[jobId] < CONFIG.priorityCooldown then
                        skip = "vừa thử vào"
                    elseif Saved.done[jobId] and os.time() - Saved.done[jobId] < CONFIG.recentSeconds then
                        skip = "vừa đánh xong boss"
                    elseif it.kind == "due" then
                        local s = App.appFind(jobId)
                        if s and not App.serverDue(s) then skip = "quá cửa sổ đến giờ" end
                    end
                    if skip then
                        Util.log("HOP (ưu tiên app) bỏ qua " .. tostring(jobId) .. ": " .. skip)
                        pending = { id = id, jobId = jobId, ok = false, error = "bỏ qua: " .. skip }
                        wanted = true
                    else
                        tried[id] = true
                        local header = "HOP (ưu tiên app) -> " .. jobId .. (name ~= "" and (" (" .. name .. ")") or "")
                        local prevPriority = Saved.priority
                        Saved.priority = { jobId = jobId, name = name, at = os.time() }
                        local failed, skipped = App.teleport(CONFIG.placeId, jobId, header, "Đang hop ưu tiên...", true, true)
                        if skipped then
                            Saved.priority = prevPriority
                            Util.saveState()
                            App.pollCommand({ hopResult = { id = id, jobId = jobId, ok = false, error = tostring(failed) } })
                            result = "stop"
                            break
                        end
                        if not failed then
                            State.floodedWait = 0
                            App.setHopWait(CONFIG.hopDelayOk)
                            result = "done"
                            break
                        end
                        Saved.priority = prevPriority
                        Util.saveState()
                        Util.log("HOP (ưu tiên app) lỗi: " .. tostring(failed))
                        Util.setLog("Hop lỗi: " .. tostring(failed), true)
                        pending = { id = id, jobId = jobId, ok = false, error = tostring(failed) }
                        wanted = true
                        if string.find(tostring(failed), "Flooded") then
                            App.pollCommand({ hopResult = pending })
                            pending = nil
                            State.floodedWait = State.floodedWait == 0 and 6 or math.min(State.floodedWait * 2, 30)
                            App.setHopWait(CONFIG.hopDelay)
                            App.pause(State.floodedWait, "Flooded, chờ")
                            result = "flooded"
                            break
                        end
                    end
                else
                    result = "empty"
                    break
                end
            else
                if pending then
                    if os.clock() - lastOkAt > 10 then break end
                    task.wait(1)
                else
                    break
                end
            end
            if os.clock() - startedAt > 120 then break end
        end
        State.hopBusy = false
        return result
    end

    function App.hop(reason)
        if State.hopBusy or Farm.isBusy() then return end
        if not App.pause(State.hopWaitNow, "Đang hop: " .. reason) then return end
        if App.readBoss() or Farm.isBusy() then return end
        local outcome = App.hopPriorityQueue()
        if outcome ~= "empty" then return end
        if not isAlive() or not Saved.autoHop or App.readBoss() or Farm.isBusy() or State.hopBusy then return end
        Util.setLog("Đang tìm server mới...")
        local target, why = App.nextTarget()
        if not target then
            Util.setLog("Lỗi tìm server: " .. tostring(why), true)
            App.pause(30, why)
            return
        end
        if not isAlive() or not Saved.autoHop or App.readBoss() or Farm.isBusy() or State.hopBusy then return end
        if why == "random" then reason = reason .. " (random)" end
        local prevPriority = Saved.priority
        Saved.priority = nil
        State.hopBusy = true
        local failed, skipped = App.teleport(target.placeId, target.jobId, "HOP " .. reason .. " -> " .. target.jobId, "Đang hop server mới...", true)
        State.hopBusy = false
        if skipped then
            Saved.priority = prevPriority
            App.setHopWait(CONFIG.hopDelay)
            return
        end
        if failed then
            Saved.priority = prevPriority
            Util.saveState()
        end
        if failed and string.find(failed, "Flooded") then
            State.floodedWait = State.floodedWait == 0 and 6 or math.min(State.floodedWait * 2, 30)
            App.setHopWait(CONFIG.hopDelay)
            Util.setLog("Flooded, chờ " .. State.floodedWait .. "s", true)
            App.pause(State.floodedWait, "Flooded")
            return
        end
        State.floodedWait = 0
        App.setHopWait(failed and CONFIG.hopDelay or CONFIG.hopDelayOk)
        if failed then
            Util.setLog("Hop lỗi: " .. tostring(failed), true)
            App.pause(2, "Thử lại")
        end
    end

    function App.appHop(cmd)
        if Farm.isBusy() then
            State.pendingCmd = cmd
            Util.log("HOP (app) hoãn vì đang đánh/rương/trái")
            return
        end
        local jobId = cmd.jobId
        if type(jobId) ~= "string" or jobId == "" or jobId == game.JobId then
            Util.log("HOP (app) bỏ qua: " .. tostring(jobId))
            return
        end
        local name = type(cmd.serverName) == "string" and cmd.serverName or ""
        local header = "HOP (app) -> " .. jobId .. (name ~= "" and (" (" .. name .. ")") or "")
        State.hopBusy = true
        local failed, skipped = App.teleport(CONFIG.placeId, jobId, header, "Đang hop (app)...", false, true)
        State.hopBusy = false
        if failed and not skipped then
            Util.log("HOP (app) lỗi: " .. tostring(failed))
            Util.setLog("Hop app lỗi: " .. tostring(failed), true)
        end
    end

    connect(Services.TeleportService.TeleportInitFailed, function(who, result)
        if who == LP then State.teleportFailed = tostring(result) end
    end)
end

-- ===== KHỐI FARM / ĐÁNH BOSS / RƯƠNG / CẤT TRÁI (theo kl_farm.lua) =====
do
    local storeTried = setmetatable({}, { __mode = "k" })
    local noclipped = {}
    local characterParts = {}
    local humanoids = {}
    local chestItems = {}
    local tried = setmetatable({}, { __mode = "k" })
    local activeChest = setmetatable({}, { __mode = "k" })

    local function finite(v)
        for _, n in ipairs({ v.X, v.Y, v.Z }) do
            if n ~= n or math.abs(n) > 1e7 then return false end
        end
        return true
    end

    local function positionOf(inst)
        if not inst or not inst.Parent then return nil end
        local p
        if inst:IsA("BasePart") then p = inst.Position
        elseif inst:IsA("Attachment") then p = inst.WorldPosition
        elseif inst:IsA("Model") then p = inst:GetPivot().Position end
        if p and finite(p) then return p end
        return nil
    end

    local function character()
        local c = LP.Character
        if not c then return nil end
        local hum = c:FindFirstChildOfClass("Humanoid")
        local root = c:FindFirstChild("HumanoidRootPart")
        if not hum or not root or hum.Health <= 0 then return nil end
        return c, hum, root
    end

    local function bossInfo(model)
        if not model or not model.Parent then return nil end
        local hum = model:FindFirstChildOfClass("Humanoid")
        if not hum then return nil end
        local pos = positionOf(model:FindFirstChild("HumanoidRootPart") or model.PrimaryPart or model)
        if not pos then return nil end
        return hum, pos
    end

    local function insideHumanoidModel(inst)
        local cur = inst.Parent
        while cur and cur ~= workspace do
            if cur:FindFirstChildOfClass("Humanoid") then return true end
            cur = cur.Parent
        end
        return false
    end

    local function anchorOf(inst)
        local cur = inst
        while cur and cur ~= workspace do
            if cur:IsA("BasePart") or cur:IsA("Attachment") or cur:IsA("Model") then return cur end
            cur = cur.Parent
        end
        return nil
    end

    function Farm.isFruitItem(tool)
        for _, weapon in ipairs(Saved.farm.weapons) do
            if weapon.Name and weapon.Name == tool.Name then return false end
        end
        return Util.matches(tool.Name, CONFIG.store.fruitMatch)
    end

    local function skipped(name)
        local at = Saved.skipFruit[name]
        return at ~= nil and os.time() - at < CONFIG.store.skipSeconds
    end

    function Farm.hasPendingFruit()
        if not Saved.farm.storeFruit then return false end
        local c = LP.Character
        local bp = LP:FindFirstChildOfClass("Backpack")
        for _, holder in ipairs({ c, bp }) do
            if holder then
                for _, item in ipairs(holder:GetChildren()) do
                    if item:IsA("Tool") and Farm.isFruitItem(item) and not skipped(item.Name) then
                        local info = storeTried[item]
                        if not info or info.count < CONFIG.store.maxTries then
                            return true
                        end
                    end
                end
            end
        end
        return false
    end

    -- Bận đánh boss, nhặt rương hoặc cất trái -> KHÔNG hop (kể cả app ra lệnh)
    function Farm.isBusy()
        if State.storing or State.resetting or State.resetTool then return true end
        if Saved.autoHop and Farm.hasPendingFruit() then return true end
        if State.target and State.target.Parent then return true end
        if State.chestGoal and State.chestGoal.inst and State.chestGoal.inst.Parent then return true end
        return false
    end

    function Farm.toolNames()
        local names, seen = {}, {}
        for _, holder in ipairs({ LP.Character, LP:FindFirstChildOfClass("Backpack") }) do
            if holder then
                for _, item in ipairs(holder:GetChildren()) do
                    if item:IsA("Tool") and not seen[item.Name] then
                        seen[item.Name] = true
                        table.insert(names, item.Name)
                    end
                end
            end
        end
        table.sort(names)
        return names
    end

    function Farm.restoreCollisions()
        for part, orig in pairs(noclipped) do
            if part.Parent then part.CanCollide = orig end
        end
        table.clear(noclipped)
    end

    local function dropTarget()
        State.target, State.lastPos, State.lastRatio = nil, nil, nil
    end

    local function markDead()
        if not State.target then return end
        State.deathPos = State.lastPos
        State.deathTime = os.clock()
        dropTarget()
        table.clear(tried)
    end

    function Farm.stopImmediate()
        State.moving = false
        dropTarget()
        State.chestGoal = nil
        Farm.restoreCollisions()
    end

    local function trackTarget()
        if not State.target then return end
        local hum, pos = bossInfo(State.target)
        if hum then
            State.lastPos = pos
            State.lastRatio = hum.Health / math.max(hum.MaxHealth, 1)
            local isHydraMid = State.target.Name == "HydraSeaKing"
                and State.target:GetAttribute("CustomName") ~= CONFIG.hydraLastPhase
            if not isHydraMid and (hum.Health <= 0 or hum:GetState() == Enum.HumanoidStateType.Dead) then
                markDead()
            end
        elseif State.lastPos and State.lastRatio and State.lastRatio < 0.03 then
            markDead()
        else
            dropTarget()
        end
    end

    local function classify(d)
        if d:IsA("Humanoid") then
            humanoids[d] = true
            return
        end
        local usable = d:IsA("ProximityPrompt") or d:IsA("ClickDetector") or d:IsA("TouchTransmitter")
        local plain = not usable and d:IsA("BasePart") and Util.matches(d.Name, { "chest" })
        if (usable or plain) and Util.chainHas(d, { "chest" }) then
            chestItems[d] = plain
        end
    end

    connect(workspace.DescendantAdded, classify)
    connect(workspace.DescendantRemoving, function(d)
        humanoids[d] = nil
        chestItems[d] = nil
    end)
    connect(LP.CharacterAdded, function()
        if CONFIG.minY == nil then State.floorY = nil end
        State.kenChar = nil
        State.kenNeedOnSpawn = true
        State.kenReadyAt = os.clock() + 1.0
    end)

    State.scanStartedAt = os.clock()
    task.spawn(function()
        local ok, err = pcall(function()
            local descendants = workspace:GetDescendants()
            for i, d in ipairs(descendants) do
                if not isAlive() then break end
                if d.Parent then classify(d) end
                if i % 1500 == 0 then task.wait() end
            end
        end)
        State.scanning = false
        State.lastScan = 0
        if not ok then warn("[klv1] initial scan: " .. tostring(err)) end
    end)

    local function findBoss(from)
        -- Ưu tiên boss chuẩn trong workspace.SeaMonster theo kl_app.lua
        local official = App.findBossModel()
        if official then return official end
        local best, bestDist = nil, math.huge
        for d in pairs(humanoids) do
            if d and d.Parent and d:IsA("Humanoid") then
                local ok, hp, maxHp = pcall(function() return d.Health, d.MaxHealth end)
                if ok and hp > 0 and maxHp >= CONFIG.minBossMaxHealth then
                    local m = d.Parent
                    if m and m:IsA("Model") and Util.matches(m.Name, CONFIG.farmBossMatch)
                        and not Services.Players:GetPlayerFromCharacter(m) then
                        local _, pos = bossInfo(m)
                        if pos and (pos - from).Magnitude < bestDist then
                            best, bestDist = m, (pos - from).Magnitude
                        end
                    end
                end
            end
        end
        return best
    end

    local function findChest(from)
        local window = State.deathTime and (os.clock() - State.deathTime) <= CONFIG.chestWindow
        local best, bestScore = nil, math.huge
        for d, plain in pairs(chestItems) do
            if d and d.Parent and (tried[d] or 0) < 5 and not insideHumanoidModel(d) then
                local anchor = anchorOf(plain and d or d.Parent)
                local pos = positionOf(anchor)
                if pos then
                    local nearDeath = window and State.deathPos
                        and (pos - State.deathPos).Magnitude <= CONFIG.chestRadius
                    local inAppChest = State.chest and State.chest.model and d:IsDescendantOf(State.chest.model)
                    local rewarded = State.chest and State.chest.rewardedAt ~= nil
                    local nearReward = false
                    if rewarded then
                        local rewardPos = State.chest.rewardPos or State.chest.position
                        nearReward = rewardPos ~= nil and (pos - rewardPos).Magnitude <= CONFIG.coinRadius
                    end
                    if not (rewarded and (inAppChest or nearReward))
                        and (inAppChest or nearDeath or Util.chainHas(d, CONFIG.islandNames)) then
                        local score = (pos - from).Magnitude + (plain and 1e8 or 0) - (inAppChest and 1e6 or 0)
                        if score < bestScore then
                            best, bestScore = { inst = d, anchor = anchor }, score
                        end
                    end
                end
            end
        end
        return best
    end

    local function useChest(inst, root)
        if not isAlive() then return false, "stopped" end
        if not inst or not inst.Parent then return false, "missing" end
        if activeChest[inst] then return false, "busy" end
        if inst:IsA("ProximityPrompt") then
            activeChest[inst] = true
            task.spawn(function()
                local ok, err = pcall(function()
                    if not isAlive() or not inst.Parent then return end
                    if type(fireproximityprompt) == "function" then
                        fireproximityprompt(inst)
                    else
                        inst:InputHoldBegin()
                        task.wait(inst.HoldDuration + 0.1)
                        if inst.Parent then inst:InputHoldEnd() end
                    end
                end)
                activeChest[inst] = nil
                if not ok then warn("[klv1] chest: " .. tostring(err)) end
            end)
            return true
        elseif inst:IsA("ClickDetector") then
            if type(fireclickdetector) ~= "function" then return false, "thiếu fireclickdetector" end
            activeChest[inst] = true
            task.spawn(function()
                local ok, err = pcall(function()
                    if isAlive() and inst.Parent then fireclickdetector(inst) end
                end)
                activeChest[inst] = nil
                if not ok then warn("[klv1] chest: " .. tostring(err)) end
            end)
            return true
        elseif inst:IsA("TouchTransmitter") then
            if type(firetouchinterest) ~= "function" then return false, "thiếu firetouchinterest" end
            local part = inst.Parent
            if not part or not part:IsA("BasePart") then return false, "no touch part" end
            if not root or not root.Parent then return false, "no root" end
            activeChest[inst] = true
            task.spawn(function()
                local ok, err = pcall(function()
                    if isAlive() and root.Parent and part.Parent then
                        firetouchinterest(root, part, 0)
                        task.wait()
                        if isAlive() and root.Parent and part.Parent then
                            firetouchinterest(root, part, 1)
                        end
                    end
                end)
                activeChest[inst] = nil
                if not ok then warn("[klv1] chest: " .. tostring(err)) end
            end)
            return true
        end
        return false, "unsupported"
    end

    local function pressKey(name)
        if not isAlive() or not okVim or Services.UserInputService:GetFocusedTextBox() then return end
        task.spawn(function()
            local ok, err = pcall(function()
                if not isAlive() then return end
                local code = Enum.KeyCode[name]
                VIM:SendKeyEvent(true, code, false, game)
                task.wait(0.05)
                if isAlive() then VIM:SendKeyEvent(false, code, false, game) end
            end)
            if not ok then warn("[klv1] key " .. name .. ": " .. tostring(err)) end
        end)
    end

    local function clickScreen()
        if not isAlive() or Services.UserInputService:GetFocusedTextBox() then return end
        task.spawn(function()
            if not isAlive() then return end
            local sent = false
            if okVim and VIM then
                local ok, err = pcall(function()
                    local cam = workspace.CurrentCamera
                    if not cam then return end
                    local size = cam.ViewportSize
                    VIM:SendMouseButtonEvent(size.X / 2, size.Y / 2, 0, true, game, 0)
                    task.wait(0.05)
                    if isAlive() then VIM:SendMouseButtonEvent(size.X / 2, size.Y / 2, 0, false, game, 0) end
                    sent = true
                end)
                if not ok then warn("[klv1] click VIM: " .. tostring(err)) end
            end
            if not sent and isAlive() then
                if type(mouse1click) == "function" then
                    pcall(mouse1click)
                elseif type(mouse1press) == "function" and type(mouse1release) == "function" then
                    pcall(function()
                        mouse1press()
                        task.wait(0.05)
                        if isAlive() then mouse1release() end
                    end)
                end
            end
        end)
    end

    local function shown(object)
        local cur = object
        while cur do
            if cur:IsA("GuiObject") and not cur.Visible then return false end
            if cur:IsA("ScreenGui") then return cur.Enabled end
            cur = cur.Parent
        end
        return false
    end

    local function visibleButtons()
        local found = {}
        for _, d in ipairs(PlayerGui:GetDescendants()) do
            if d:IsA("GuiButton") and (not UI.screen or not d:IsDescendantOf(UI.screen)) and shown(d) then
                found[d] = true
            end
        end
        return found
    end

    local function buttonText(button)
        local text = button:IsA("TextButton") and button.Text or ""
        for _, d in ipairs(button:GetDescendants()) do
            if d:IsA("TextLabel") then text = text .. " " .. d.Text end
        end
        return text
    end

    local function isStoreButton(button)
        local text = buttonText(button)
        return Util.matches(text, CONFIG.store.buttonText) and not Util.matches(text, { "eat", "drop" })
    end

    local lastStoreButton = nil -- bảng cất trái còn mở từ lần trước

    local function findStoreButton(before)
        local now = visibleButtons()
        for button in pairs(now) do
            if not before[button] and isStoreButton(button) then return button end
        end
        if lastStoreButton and now[lastStoreButton] and isStoreButton(lastStoreButton) then
            return lastStoreButton
        end
        return nil
    end

    local function tapButton(button, useInset, touch)
        if not okVim then return end
        local pos = button.AbsolutePosition + button.AbsoluteSize / 2
        local sg = button:FindFirstAncestorOfClass("ScreenGui")
        if useInset and sg and not sg.IgnoreGuiInset then
            pos = pos + game:GetService("GuiService"):GetGuiInset()
        end
        if UI.screen then UI.screen.Enabled = false end
        task.wait(0.1)
        pcall(function()
            if touch then
                VIM:SendTouchEvent(8, 0, pos.X, pos.Y)
                task.wait(0.1)
                VIM:SendTouchEvent(8, 2, pos.X, pos.Y)
            else
                VIM:SendMouseButtonEvent(pos.X, pos.Y, 0, true, game, 0)
                task.wait(0.1)
                VIM:SendMouseButtonEvent(pos.X, pos.Y, 0, false, game, 0)
            end
        end)
        if UI.screen then UI.screen.Enabled = true end
    end

    local pressMethods = {
        function(button)
            if type(firesignal) ~= "function" then return end
            local signal = button.MouseButton1Click
            if type(getconnections) == "function" and #getconnections(signal) == 0 then
                signal = button.Activated
            end
            firesignal(signal)
        end,
        function(button)
            if type(getconnections) ~= "function" then return end
            for _, name in ipairs({ "Activated", "MouseButton1Click", "MouseButton1Down", "MouseButton1Up" }) do
                for _, conn in ipairs(getconnections(button[name])) do
                    pcall(function() conn:Fire() end)
                end
            end
        end,
        function(button) tapButton(button, true) end,
        function(button) tapButton(button, false) end,
        function(button) tapButton(button, true, true) end,
    }

    -- Trái đã rời balo và tay = cất xong
    local function stillHave(tool)
        local parent = tool.Parent
        return parent ~= nil and (parent == LP.Character or parent == LP:FindFirstChildOfClass("Backpack"))
    end

    local function nextFruit(c)
        local now = os.clock()
        for _, holder in ipairs({ c, LP:FindFirstChildOfClass("Backpack") }) do
            if holder then
                for _, item in ipairs(holder:GetChildren()) do
                    if item:IsA("Tool") and Farm.isFruitItem(item) and not skipped(item.Name) then
                        local info = storeTried[item]
                        if not info or (info.count < CONFIG.store.maxTries and now >= info.nextAt) then
                            return item
                        end
                    end
                end
            end
        end
        return nil
    end

    local function storeFruit(hum, tool)
        State.storing = true
        local name = tool.Name
        local info = storeTried[tool] or { count = 0, nextAt = 0 }
        info.count = info.count + 1
        info.nextAt = os.clock() + CONFIG.store.retryDelay
        storeTried[tool] = info
        Util.setLog("Đang cất trái: " .. name)
        task.spawn(function()
            local stored = false
            local ok, err = pcall(function()
                task.wait(0.3)
                if not isAlive() or not hum.Parent or not tool.Parent then return end
                -- chụp danh sách nút TRƯỚC khi cầm trái, vì bảng có thể hiện ngay lúc cầm
                local before = visibleButtons()
                hum:EquipTool(tool)
                task.wait(CONFIG.equipDelay)
                if not isAlive() or not hum.Parent or not tool.Parent then return end
                tool:Activate()

                local button = nil
                local started, clicked = os.clock(), false
                while isAlive() and not button and os.clock() - started < 4 do
                    task.wait(0.3)
                    button = findStoreButton(before)
                    -- Activate không mở bảng thì bấm thêm vào màn hình
                    if not button and not clicked and os.clock() - started >= 2 then
                        clicked = true
                        clickScreen()
                    end
                end

                if button then
                    lastStoreButton = button
                    for _, press in ipairs(pressMethods) do
                        if not isAlive() or not button.Parent or not shown(button) then break end
                        pcall(press, button)
                        task.wait(1)
                        if not stillHave(tool) then break end
                    end
                    task.wait(0.5)
                end

                stored = not stillHave(tool)
                if stored then
                    info.count = CONFIG.store.maxTries
                    State.clickBlockedUntil = 0
                    Util.log("STORE ok " .. name)
                else
                    State.clickBlockedUntil = os.clock() + CONFIG.store.clickBlockSeconds
                    local why = button and "bấm nút nhưng trái vẫn còn " or "không thấy nút cất trái "
                    Util.setLog("Lỗi: " .. why .. name, true)
                    Util.log("STORE fail: " .. why .. name)
                    for b in pairs(visibleButtons()) do
                        Util.log("BUTTON " .. b:GetFullName() .. " | " .. buttonText(b))
                    end
                    Util.saveLog()
                    if button then info.pressFails = (info.pressFails or 0) + 1 end
                    -- chỉ reset khi cả 2 lần đều bấm được nút mà trái vẫn còn
                    if (info.pressFails or 0) >= CONFIG.store.maxTries then State.resetTool = tool end
                end
            end)
            info.nextAt = os.clock() + CONFIG.store.retryDelay
            if not ok then Util.setLog("Lỗi cất trái: " .. tostring(err), true) end
            if hum and hum.Parent and tool and (tool.Parent == hum.Parent or stored) then
                pcall(function() hum:UnequipTools() end)
            end
            State.storing = false
        end)
    end

    -- Chết để bỏ trái không cất được; sống lại vẫn còn thì bỏ qua trái đó
    local function resetForFruit(hum)
        local name = State.resetTool.Name
        local oldChar = LP.Character
        State.resetTool = nil
        State.resetting = true
        Util.setLog("Reset để bỏ trái: " .. name)
        Util.log("RESET bỏ trái " .. name)
        Util.saveLog()
        task.spawn(function()
            pcall(function()
                hum.Health = 0
                local started = os.clock()
                while isAlive() and LP.Character == oldChar and os.clock() - started < 20 do task.wait(0.5) end
                task.wait(5) -- chờ game phát lại đồ
                local bp = LP:FindFirstChildOfClass("Backpack")
                local c = LP.Character
                if (bp and bp:FindFirstChild(name)) or (c and c:FindFirstChild(name)) then
                    Saved.skipFruit[name] = os.time()
                    Util.saveState()
                    Util.log("Bỏ qua trái: " .. name)
                end
            end)
            State.resetting = false
        end)
    end

    local function toolNamed(c, name)
        local bp = LP:FindFirstChildOfClass("Backpack")
        local tool = c:FindFirstChild(name) or (bp and bp:FindFirstChild(name))
        if tool and tool:IsA("Tool") then return tool end
        return nil
    end

    local function ownedWeapons(c)
        local list, configured = {}, false
        for _, w in ipairs(Saved.farm.weapons) do
            if w.Use and w.Name and w.Name ~= "" then
                configured = true
                local t = toolNamed(c, w.Name)
                if t then table.insert(list, { config = w, tool = t }) end
            end
        end
        return list, configured
    end

    local function attack(c, hum, now)
        if State.storing then return nil end
        local list, configured = ownedWeapons(c)
        local tool, weapon
        if #list > 0 then
            if State.weaponSince == 0 then
                State.weaponSince = now
            elseif now - State.weaponSince >= Saved.farm.switchInterval then
                State.weaponSince = now
                State.weaponIndex = State.weaponIndex + 1
            end
            local entry = list[(State.weaponIndex - 1) % #list + 1]
            tool, weapon = entry.tool, entry.config
        elseif configured then
            return "Không thấy vũ khí đã chọn"
        else
            local candidates = {}
            local held = c:FindFirstChildOfClass("Tool")
            if held then table.insert(candidates, held) end
            local bp = LP:FindFirstChildOfClass("Backpack")
            if bp then
                for _, item in ipairs(bp:GetChildren()) do
                    if item:IsA("Tool") then table.insert(candidates, item) end
                end
            end
            for _, item in ipairs(candidates) do
                if not Farm.isFruitItem(item) then
                    for _, cfg in ipairs(Saved.farm.weapons) do
                        local mlist = cfg.Use and CONFIG.weaponMatch[cfg.Kind]
                        if cfg.Use and mlist and Util.matches(item.Name, mlist) then
                            tool, weapon = item, cfg
                            break
                        end
                    end
                    if tool then break end
                end
            end
            if not tool then
                for _, item in ipairs(candidates) do
                    if not Farm.isFruitItem(item) then
                        tool = item
                        for _, cfg in ipairs(Saved.farm.weapons) do
                            if cfg.Use then weapon = cfg break end
                        end
                        break
                    end
                end
            end
            if not tool then return "Chưa có vũ khí trong balo" end
        end
        if not tool or not weapon or Farm.isFruitItem(tool) then return nil end

        if tool.Parent ~= c then
            hum:EquipTool(tool)
            State.equippedAt = now
            return nil
        end
        if now - State.equippedAt < CONFIG.equipDelay then return nil end

        if weapon.M1 and now - State.lastClick >= CONFIG.clickInterval then
            State.lastClick = now
            if CONFIG.m1Mode ~= "click" then pcall(function() tool:Activate() end) end
            if CONFIG.m1Mode ~= "activate" and now >= State.clickBlockedUntil then clickScreen() end
        end
        if now - State.lastSkill >= CONFIG.skillInterval then
            for _ = 1, #KEY_ORDER do
                State.skillIndex = State.skillIndex % #KEY_ORDER + 1
                local key = KEY_ORDER[State.skillIndex]
                if weapon.Skills[key] then
                    State.lastSkill = now
                    pressKey(key)
                    break
                end
            end
        end
        return nil
    end

    local function moveTo(root, goal, face)
        State.moving = true
        local flat = Vector3.new(face.X - goal.X, 0, face.Z - goal.Z)
        if flat.Magnitude > 0.1 then
            root.CFrame = CFrame.lookAt(goal, goal + flat)
        else
            root.CFrame = root.CFrame.Rotation + goal
        end
        root.AssemblyLinearVelocity = Vector3.zero
    end

    connect(Services.RunService.Stepped, function()
        if not State.moving then return end
        for _, part in ipairs(characterParts) do
            if part.Parent then
                if noclipped[part] == nil then noclipped[part] = part.CanCollide end
                if part.CanCollide then part.CanCollide = false end
            end
        end
    end)

    local function heartbeatStep()
        if not isAlive() then return end
        local now = os.clock()
        trackTarget()
        local c, hum, root = character()
        if not c then
            State.moving = false
            Farm.restoreCollisions()
            return
        end
        if not Saved.autoHop then
            Farm.stopImmediate()
            return
        end
        if not State.floorY and CONFIG.minY == nil then
            State.floorY = root.Position.Y
        end
        -- Auto Haki Quan Sát (phím Y): bật khi có boss hoặc vừa hồi sinh (1 lần/đời nhân vật)
        if Saved.farm.autoKen and State.kenChar ~= c and now >= State.kenReadyAt then
            if State.kenNeedOnSpawn or State.target then
                State.kenChar = c
                State.kenNeedOnSpawn = false
                pressKey(CONFIG.kenKey)
                Util.log("AUTO KEN pressed " .. CONFIG.kenKey)
            end
        end
        if State.scanning then
            if State.scanStartedAt and now - State.scanStartedAt >= 10 then
                State.scanning = false
            else
                State.moving = false
                Farm.restoreCollisions()
                Util.setLog("Đang quét bản đồ...")
                return
            end
        end

        if now - State.lastScan >= CONFIG.scanInterval then
            State.lastScan = now
            table.clear(characterParts)
            for _, part in ipairs(c:GetDescendants()) do
                if part:IsA("BasePart") then table.insert(characterParts, part) end
            end
            if not State.target then
                local b = findBoss(root.Position)
                if b then
                    local bh, bp = bossInfo(b)
                    if bh then
                        dropTarget()
                        State.target = b
                        State.lastPos = bp
                        State.lastRatio = bh.Health / math.max(bh.MaxHealth, 1)
                    end
                end
            end
            State.chestGoal = nil
            if not State.target then State.chestGoal = findChest(root.Position) end
            State.topPart = nil
            if State.target then
                for _, d in ipairs(State.target:GetDescendants()) do
                    if d:IsA("BasePart") and (not State.topPart or d.Position.Y > State.topPart.Position.Y) then
                        State.topPart = d
                    end
                end
            elseif Saved.farm.storeFruit and not State.storing then
                local fruit = nextFruit(c)
                if fruit then storeFruit(hum, fruit) end
            end
        end

        if State.resetting then
            State.moving = false
            Farm.restoreCollisions()
            return
        end
        if State.resetTool and not State.target and not State.chestGoal and not State.storing then
            -- vừa hạ boss mà rương chưa nhận thì chờ (tối đa 90s)
            local waitingChest = State.bossDiedAt and not State.chestReward
                and not (State.chest and State.chest.goneAt)
                and now - State.bossDiedAt < CONFIG.afterDeath
            if not State.resetTool.Parent then
                State.resetTool = nil
            elseif not waitingChest then
                State.moving = false
                Farm.restoreCollisions()
                resetForFruit(hum)
                return
            end
        end

        if State.target then
            local bossHum, pos = bossInfo(State.target)
            if not bossHum then
                dropTarget()
                State.moving = false
                Farm.restoreCollisions()
                return
            end
            local goal = pos + Vector3.new(0, Saved.farm.hoverHeight, CONFIG.hoverBack)
            local aim = pos
            if State.floorY and goal.Y < State.floorY then
                if State.topPart and State.topPart.Parent then aim = State.topPart.Position end
                goal = Vector3.new(aim.X, math.max(aim.Y + Saved.farm.hoverHeight, State.floorY), aim.Z + CONFIG.hoverBack)
            end
            moveTo(root, goal, aim)
            local atkNote = attack(c, hum, now)
            if atkNote then
                Util.setLog(atkNote, true)
            else
                Util.setLog("Đang đánh " .. State.bossName .. "...")
            end
        elseif State.chestGoal then
            if State.chest and State.chest.rewardedAt then
                State.chestGoal = nil
                State.moving = false
                Farm.restoreCollisions()
                return
            end
            local goal = State.chestGoal
            local pos = positionOf(goal.anchor)
            if not pos or not goal.inst.Parent then
                State.chestGoal = nil
                State.moving = false
                Farm.restoreCollisions()
                return
            end
            Util.setLog("Đang nhặt rương...")
            moveTo(root, pos + Vector3.new(0, 3, 0), pos)
            if now - State.lastUse >= 1.5 then
                State.lastUse = now
                local used, reason = useChest(goal.inst, root)
                if used then
                    tried[goal.inst] = (tried[goal.inst] or 0) + 1
                elseif reason ~= "busy" then
                    Util.setLog("Lỗi rương: " .. tostring(reason), true)
                end
            end
        else
            State.moving = false
            Farm.restoreCollisions()
        end
    end

    connect(Services.RunService.Heartbeat, function()
        if not isAlive() then return end
        local ok, err = pcall(heartbeatStep)
        if not ok then
            State.moving = false
            Farm.restoreCollisions()
            local now = os.clock()
            local msg = tostring(err)
            if msg ~= State.lastErrMsg or now - State.lastErrAt >= 5 then
                State.lastErrMsg = msg
                State.lastErrAt = now
                warn("[klv1] heartbeat: " .. msg)
            end
            Util.setLog("Lỗi: " .. string.sub(msg, 1, 50), true)
        end
    end)
end

-- ===== KHỐI GUI MỚI (giống ảnh 1000051295.png + bảng cài đặt bánh răng) =====
do
    local function make(className, props, parent)
        local item = Instance.new(className)
        for k, v in pairs(props) do item[k] = v end
        item.Parent = parent
        return item
    end

    local function corner(r, parent)
        return make("UICorner", { CornerRadius = UDim.new(0, r) }, parent)
    end

    local function stroke(color, thickness, parent)
        return make("UIStroke", { Color = color, Thickness = thickness, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, parent)
    end

    local screen = make("ScreenGui", {
        Name = "KLAllGui",
        ResetOnSpawn = false,
        DisplayOrder = 999,
        ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
    }, nil)
    if not pcall(function() screen.Parent = gethui and gethui() or game:GetService("CoreGui") end) then
        screen.Parent = PlayerGui
    end
    UI.screen = screen

    local CARD_W, CARD_H = 300, 126
    local card = make("Frame", {
        Name = "MainCard",
        Size = UDim2.fromOffset(CARD_W, CARD_H),
        Position = UDim2.fromOffset(18, 90),
        BackgroundColor3 = Color3.fromRGB(18, 22, 30),
        BorderSizePixel = 0,
        Active = true,
    }, screen)
    corner(14, card)
    stroke(Color3.fromRGB(48, 56, 70), 1, card)

    local vp = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize or Vector2.new(800, 400)
    local scale = math.min(1, math.max(0.72, (vp.X - 24) / 360))
    make("UIScale", { Scale = scale }, card)

    -- Hàng trên: Bánh răng | Nút ON/OFF | Chấm trạng thái
    local gearBtn = make("TextButton", {
        Size = UDim2.fromOffset(38, 36),
        Position = UDim2.fromOffset(10, 10),
        BackgroundColor3 = Color3.fromRGB(36, 42, 54),
        Text = "⚙",
        TextColor3 = Color3.fromRGB(235, 240, 248),
        TextSize = 20,
        Font = Enum.Font.GothamBold,
        BorderSizePixel = 0,
    }, card)
    corner(10, gearBtn)

    local onBtn = make("TextButton", {
        Size = UDim2.fromOffset(196, 36),
        Position = UDim2.fromOffset(56, 10),
        BackgroundColor3 = Color3.fromRGB(0, 200, 100),
        Text = "ON",
        TextColor3 = Color3.new(1, 1, 1),
        TextSize = 18,
        Font = Enum.Font.GothamBold,
        BorderSizePixel = 0,
    }, card)
    corner(10, onBtn)

    local dotGlow = make("Frame", {
        Size = UDim2.fromOffset(22, 22),
        Position = UDim2.fromOffset(264, 17),
        BackgroundColor3 = Color3.fromRGB(239, 68, 68),
        BackgroundTransparency = 0.72,
        BorderSizePixel = 0,
    }, card)
    corner(99, dotGlow)

    local dot = make("Frame", {
        Size = UDim2.fromOffset(12, 12),
        Position = UDim2.fromOffset(5, 5),
        BackgroundColor3 = Color3.fromRGB(239, 68, 68),
        BorderSizePixel = 0,
    }, dotGlow)
    corner(99, dot)

    -- Hộp trong: Boss + Thời gian | Divider | Log
    local infoBox = make("Frame", {
        Size = UDim2.fromOffset(CARD_W - 20, 62),
        Position = UDim2.fromOffset(10, 54),
        BackgroundColor3 = Color3.fromRGB(11, 14, 20),
        BorderSizePixel = 0,
    }, card)
    corner(10, infoBox)
    stroke(Color3.fromRGB(34, 40, 52), 1, infoBox)

    local bossNameLbl = make("TextLabel", {
        Size = UDim2.new(0.62, -10, 0, 28),
        Position = UDim2.fromOffset(10, 2),
        BackgroundTransparency = 1,
        Text = "Seaking",
        TextColor3 = Color3.new(1, 1, 1),
        TextSize = 15,
        Font = Enum.Font.GothamBold,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd,
    }, infoBox)

    local bossTimeLbl = make("TextLabel", {
        Size = UDim2.new(0.38, -10, 0, 28),
        Position = UDim2.new(0.62, 0, 0, 2),
        BackgroundTransparency = 1,
        Text = "--",
        TextColor3 = Color3.fromRGB(245, 165, 36),
        TextSize = 15,
        Font = Enum.Font.GothamBold,
        TextXAlignment = Enum.TextXAlignment.Right,
    }, infoBox)

    make("Frame", {
        Size = UDim2.new(1, -16, 0, 1),
        Position = UDim2.fromOffset(8, 32),
        BackgroundColor3 = Color3.fromRGB(34, 40, 52),
        BorderSizePixel = 0,
    }, infoBox)

    local logLbl = make("TextLabel", {
        Size = UDim2.new(1, -16, 0, 26),
        Position = UDim2.fromOffset(10, 34),
        BackgroundTransparency = 1,
        Text = "Log: Sẵn sàng",
        TextColor3 = Color3.fromRGB(34, 197, 94),
        TextSize = 12,
        Font = Enum.Font.Gotham,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd,
    }, infoBox)

    -- Kéo thả card (cảm ứng & chuột)
    local dragging, dragInput, dragStart, startPos = false, nil, nil, nil
    connect(card.InputBegan, function(input)
        if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
            dragging, dragInput, dragStart, startPos = true, input, input.Position, card.Position
        end
    end)
    connect(Services.UserInputService.InputChanged, function(input)
        if not dragging then return end
        if input == dragInput or (dragInput and dragInput.UserInputType == Enum.UserInputType.MouseButton1
            and input.UserInputType == Enum.UserInputType.MouseMovement) then
            local delta = input.Position - dragStart
            card.Position = UDim2.fromOffset(startPos.X.Offset + delta.X, startPos.Y.Offset + delta.Y)
        end
    end)
    connect(Services.UserInputService.InputEnded, function(input)
        if input == dragInput then dragging, dragInput = false, nil end
    end)

    -- Bảng cài đặt (bánh răng)
    local panel = make("Frame", {
        Name = "SettingsPanel",
        Size = UDim2.fromOffset(300, 300),
        Position = UDim2.fromOffset(0, CARD_H + 6),
        BackgroundColor3 = Color3.fromRGB(16, 20, 28),
        BorderSizePixel = 0,
        Visible = false,
    }, card)
    corner(12, panel)
    stroke(Color3.fromRGB(48, 56, 70), 1, panel)

    local scroll = make("ScrollingFrame", {
        Size = UDim2.new(1, -12, 1, -12),
        Position = UDim2.fromOffset(6, 6),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ScrollBarThickness = 4,
        CanvasSize = UDim2.new(),
        AutomaticCanvasSize = Enum.AutomaticSize.Y,
    }, panel)
    make("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }, scroll)

    local order = 0
    local function nextOrder() order = order + 1; return order end

    local function pill(parent, text, active, size, onClick)
        local b = make("TextButton", {
            Size = size,
            BackgroundColor3 = active and Color3.fromRGB(0, 175, 90) or Color3.fromRGB(42, 48, 60),
            Text = text,
            TextColor3 = Color3.new(1, 1, 1),
            TextSize = 12,
            Font = Enum.Font.GothamBold,
            BorderSizePixel = 0,
        }, parent)
        corner(6, b)
        connect(b.Activated, function() onClick(b) end)
        return b
    end

    local function setPillColor(btn, active)
        btn.BackgroundColor3 = active and Color3.fromRGB(0, 175, 90) or Color3.fromRGB(42, 48, 60)
    end

    -- Tiêu đề + nút đóng
    local hdr = make("Frame", { Size = UDim2.new(1, -6, 0, 24), BackgroundTransparency = 1, LayoutOrder = nextOrder() }, scroll)
    make("TextLabel", {
        Size = UDim2.new(1, -30, 1, 0), BackgroundTransparency = 1,
        Text = "Cài đặt (" .. CONFIG.version .. ")", TextColor3 = Color3.new(1, 1, 1),
        TextSize = 13, Font = Enum.Font.GothamBold, TextXAlignment = Enum.TextXAlignment.Left,
    }, hdr)
    local closeX = make("TextButton", {
        Size = UDim2.fromOffset(24, 22), Position = UDim2.new(1, -24, 0, 1),
        BackgroundColor3 = Color3.fromRGB(120, 40, 48), Text = "✕",
        TextColor3 = Color3.new(1, 1, 1), TextSize = 12, Font = Enum.Font.GothamBold, BorderSizePixel = 0,
    }, hdr)
    corner(6, closeX)
    connect(closeX.Activated, function() panel.Visible = false end)

    -- Từng loại vũ khí: Melee / Sword / Fruit
    for _, w in ipairs(Saved.farm.weapons) do
        local box = make("Frame", {
            Size = UDim2.new(1, -6, 0, 84),
            BackgroundColor3 = Color3.fromRGB(24, 29, 39),
            BorderSizePixel = 0,
            LayoutOrder = nextOrder(),
        }, scroll)
        corner(8, box)

        local useBtn = pill(box, w.Kind .. (w.Use and ": ON" or ": OFF"), w.Use, UDim2.fromOffset(92, 24), function(b)
            w.Use = not w.Use
            b.Text = w.Kind .. (w.Use and ": ON" or ": OFF")
            setPillColor(b, w.Use)
            Util.saveState()
        end)
        useBtn.Position = UDim2.fromOffset(6, 6)

        local pickBtn = make("TextButton", {
            Size = UDim2.new(1, -110, 0, 24),
            Position = UDim2.fromOffset(104, 6),
            BackgroundColor3 = Color3.fromRGB(36, 44, 58),
            Text = w.Name or "Tự chọn (balo)",
            TextColor3 = Color3.fromRGB(230, 236, 245),
            TextSize = 11, Font = Enum.Font.Gotham, BorderSizePixel = 0,
            TextTruncate = Enum.TextTruncate.AtEnd,
        }, box)
        corner(6, pickBtn)
        connect(pickBtn.Activated, function()
            local tools = Farm.toolNames()
            local options = { "" } -- "" = tự chọn
            for _, t in ipairs(tools) do table.insert(options, t) end
            local curIdx = 1
            for i, name in ipairs(options) do
                if (w.Name or "") == name then curIdx = i break end
            end
            local nextName = options[curIdx % #options + 1]
            w.Name = nextName ~= "" and nextName or nil
            pickBtn.Text = w.Name or "Tự chọn (balo)"
            Util.saveState()
        end)

        -- Hàng M1 + Z X C V B
        local m1Btn = pill(box, "M1", w.M1, UDim2.fromOffset(42, 24), function(b)
            w.M1 = not w.M1
            setPillColor(b, w.M1)
            Util.saveState()
        end)
        m1Btn.Position = UDim2.fromOffset(6, 36)

        for idx, k in ipairs(KEY_ORDER) do
            local kb = pill(box, k, w.Skills[k], UDim2.fromOffset(38, 24), function(b)
                w.Skills[k] = not w.Skills[k]
                setPillColor(b, w.Skills[k])
                Util.saveState()
            end)
            kb.Position = UDim2.fromOffset(52 + (idx - 1) * 42, 36)
        end

        make("TextLabel", {
            Size = UDim2.new(1, -12, 0, 16), Position = UDim2.fromOffset(6, 63),
            BackgroundTransparency = 1,
            Text = "Bấm ô tên để đổi vũ khí trong balo",
            TextColor3 = Color3.fromRGB(130, 142, 162), TextSize = 10,
            Font = Enum.Font.Gotham, TextXAlignment = Enum.TextXAlignment.Left,
        }, box)
    end

    -- Thời gian đổi vũ khí & Độ cao bay
    local function stepperRow(labelText, getVal, step, minV, maxV, fmt, setVal)
        local row = make("Frame", {
            Size = UDim2.new(1, -6, 0, 28),
            BackgroundColor3 = Color3.fromRGB(24, 29, 39),
            BorderSizePixel = 0, LayoutOrder = nextOrder(),
        }, scroll)
        corner(8, row)
        make("TextLabel", {
            Size = UDim2.new(0.56, 0, 1, 0), Position = UDim2.fromOffset(8, 0),
            BackgroundTransparency = 1, Text = labelText, TextColor3 = Color3.new(1, 1, 1),
            TextSize = 12, Font = Enum.Font.Gotham, TextXAlignment = Enum.TextXAlignment.Left,
        }, row)
        local valLbl = make("TextLabel", {
            Size = UDim2.fromOffset(48, 28), Position = UDim2.new(1, -104, 0, 0),
            BackgroundTransparency = 1, Text = fmt(getVal()),
            TextColor3 = Color3.fromRGB(245, 165, 36), TextSize = 12, Font = Enum.Font.GothamBold,
        }, row)
        local minus = make("TextButton", {
            Size = UDim2.fromOffset(26, 22), Position = UDim2.new(1, -56, 0, 3),
            BackgroundColor3 = Color3.fromRGB(48, 56, 70), Text = "-",
            TextColor3 = Color3.new(1, 1, 1), TextSize = 14, Font = Enum.Font.GothamBold, BorderSizePixel = 0,
        }, row)
        corner(6, minus)
        local plus = make("TextButton", {
            Size = UDim2.fromOffset(26, 22), Position = UDim2.new(1, -28, 0, 3),
            BackgroundColor3 = Color3.fromRGB(48, 56, 70), Text = "+",
            TextColor3 = Color3.new(1, 1, 1), TextSize = 14, Font = Enum.Font.GothamBold, BorderSizePixel = 0,
        }, row)
        corner(6, plus)
        connect(minus.Activated, function()
            local v = math.clamp(getVal() - step, minV, maxV)
            setVal(v); valLbl.Text = fmt(v); Util.saveState()
        end)
        connect(plus.Activated, function()
            local v = math.clamp(getVal() + step, minV, maxV)
            setVal(v); valLbl.Text = fmt(v); Util.saveState()
        end)
    end

    stepperRow("Đổi vũ khí", function() return Saved.farm.switchInterval end, 1, 1, 30,
        function(v) return tostring(v) .. "s" end, function(v) Saved.farm.switchInterval = v end)
    stepperRow("Bay trên boss", function() return Saved.farm.hoverHeight end, 5, 5, 120,
        function(v) return tostring(v) end, function(v) Saved.farm.hoverHeight = v end)

    -- Bật/tắt cất trái
    local storeRow = make("Frame", { Size = UDim2.new(1, -6, 0, 28), BackgroundTransparency = 1, LayoutOrder = nextOrder() }, scroll)
    local storeBtn = pill(storeRow, "Cất trái: " .. (Saved.farm.storeFruit and "ON" or "OFF"),
        Saved.farm.storeFruit, UDim2.new(1, 0, 1, 0), function(b)
            Saved.farm.storeFruit = not Saved.farm.storeFruit
            b.Text = "Cất trái: " .. (Saved.farm.storeFruit and "ON" or "OFF")
            setPillColor(b, Saved.farm.storeFruit)
            Util.saveState()
        end)
    storeBtn.Position = UDim2.fromOffset(0, 0)

    -- Bật/tắt Auto Haki Quan Sát (Y)
    local kenRow = make("Frame", { Size = UDim2.new(1, -6, 0, 28), BackgroundTransparency = 1, LayoutOrder = nextOrder() }, scroll)
    local kenBtn = pill(kenRow, "Haki Quan Sát (Y): " .. (Saved.farm.autoKen and "ON" or "OFF"),
        Saved.farm.autoKen, UDim2.new(1, 0, 1, 0), function(b)
            Saved.farm.autoKen = not Saved.farm.autoKen
            b.Text = "Haki Quan Sát (Y): " .. (Saved.farm.autoKen and "ON" or "OFF")
            setPillColor(b, Saved.farm.autoKen)
            if Saved.farm.autoKen then State.kenChar = nil end
            Util.saveState()
        end)
    kenBtn.Position = UDim2.fromOffset(0, 0)

    -- Nút tắt hoàn toàn script
    local killRow = make("Frame", { Size = UDim2.new(1, -6, 0, 26), BackgroundTransparency = 1, LayoutOrder = nextOrder() }, scroll)
    local killBtn = make("TextButton", {
        Size = UDim2.new(1, 0, 1, 0), BackgroundColor3 = Color3.fromRGB(95, 32, 40),
        Text = "Đóng hẳn script", TextColor3 = Color3.new(1, 1, 1),
        TextSize = 12, Font = Enum.Font.GothamBold, BorderSizePixel = 0,
    }, killRow)
    corner(6, killBtn)

    function UI.refreshOn()
        onBtn.Text = Saved.autoHop and "ON" or "OFF"
        onBtn.BackgroundColor3 = Saved.autoHop and Color3.fromRGB(0, 200, 100) or Color3.fromRGB(58, 66, 80)
    end

    function UI.refreshDot()
        local ok = State.lastAppOkAt > 0 and (os.clock() - State.lastAppOkAt) <= CONFIG.connTimeout
        local col = ok and Color3.fromRGB(0, 230, 118) or Color3.fromRGB(239, 68, 68)
        dot.BackgroundColor3 = col
        dotGlow.BackgroundColor3 = col
    end

    function UI.refreshLog()
        logLbl.Text = "Log: " .. State.logText
        logLbl.TextColor3 = State.logIsErr and Color3.fromRGB(248, 113, 113) or Color3.fromRGB(34, 197, 94)
    end

    function UI.refreshBoss()
        bossNameLbl.Text = State.bossName
        bossTimeLbl.Text = State.bossTime
    end

    connect(gearBtn.Activated, function()
        panel.Visible = not panel.Visible
    end)

    connect(onBtn.Activated, function()
        Saved.autoHop = not Saved.autoHop
        if Saved.autoHop then
            State.clickBlockedUntil = 0
            State.lastScan = 0
            Util.setLog("Đang tìm boss...")
        else
            Farm.stopImmediate()
            State.hopNote = "tắt"
            Util.setLog("Đã tắt")
        end
        UI.refreshOn()
        Util.saveState()
    end)

    connect(killBtn.Activated, function()
        if globals.KLAllClose then globals.KLAllClose() end
    end)

    UI.refreshOn()
    UI.refreshDot()
    UI.refreshBoss()
    UI.refreshLog()
end

-- ===== ĐÓNG SCRIPT AN TOÀN =====
local function close()
    if not isAlive() then return end
    alive = false
    Farm.stopImmediate()
    Util.saveLog()
    for _, c in ipairs(connections) do pcall(function() c:Disconnect() end) end
    if UI.screen then UI.screen:Destroy() end
    if globals.KLAllClose == close then globals.KLAllClose = nil end
    if globals.KLAllRun == runToken then globals.KLAllRun = nil end
end
globals.KLAllClose = close

-- ===== VÒNG LẶP 1: GỬI BÁO CÁO /report =====
task.spawn(function()
    if not game:IsLoaded() then game.Loaded:Wait() end
    local deadline = os.clock() + 15
    while isAlive() and App.statValue("lvl") == nil and os.clock() < deadline do task.wait(0.5) end
    local nextSend, urgent, lastFin, lastBoss, lastStage = 0, true, nil, nil, nil
    while isAlive() do
        local ok = pcall(function()
            local fin = App.readFin()
            if fin ~= nil then
                if lastFin == nil or fin ~= lastFin then urgent = true end
                lastFin = fin
            end
            local boss = App.readBoss()
            if boss ~= nil then
                if lastBoss ~= nil and boss ~= lastBoss then urgent = true end
                lastBoss = boss
            end
            local stage = App.readStage()
            if stage ~= nil and stage ~= lastStage then
                if lastStage ~= nil or nextSend > 0 then urgent = true end
                lastStage = stage
            end
            if urgent or os.clock() >= nextSend then
                urgent = false
                nextSend = os.clock() + (App.sendReport() and CONFIG.reportEvery or CONFIG.retryEvery)
            end
        end)
        if not ok then nextSend = os.clock() + CONFIG.retryEvery end
        task.wait(1)
    end
end)

-- ===== VÒNG LẶP 2: HỎI /command & THỰC THI LỆNH HOP TAY (không hop khi đang bận) =====
task.spawn(function()
    if not game:IsLoaded() then game.Loaded:Wait() end
    while isAlive() do
        local ok = pcall(function()
            if State.hopBusy then return end
            local data = App.pollCommand()
            if type(data) == "table" and data.ok == true then
                App.appUpdate(data)
            else
                App.appClear()
            end
            local cmd = type(data) == "table" and type(data.command) == "table" and data.command or nil
            if cmd and type(cmd.id) == "string" and cmd.id ~= State.lastCommandId then
                State.lastCommandId = cmd.id
                State.pendingCmd = cmd
            end
            if State.pendingCmd and not State.hopBusy and not Farm.isBusy() then
                local runCmd = State.pendingCmd
                State.pendingCmd = nil
                App.appHop(runCmd)
            end
        end)
        if not ok then Util.log("command loop error") end
        task.wait(CONFIG.pollEvery)
    end
end)

-- ===== VÒNG LẶP 3: CẬP NHẬT WORLD / UI =====
task.spawn(function()
    if not game:IsLoaded() then game.Loaded:Wait() end
    local ticks = 0
    while isAlive() do
        pcall(function()
            App.updateWorld()
            UI.refreshBoss()
            UI.refreshDot()
        end)
        ticks = ticks + 1
        if ticks % 15 == 0 then Util.saveLog() end
        task.wait(1)
    end
end)

-- ===== VÒNG LẶP 4: ĐIỀU PHỐI AUTO (tìm server -> chờ boss -> đánh -> rương -> trái -> hop) =====
task.spawn(function()
    if not game:IsLoaded() then game.Loaded:Wait() end
    while isAlive() do
        local ok, err = pcall(function()
            local boss = App.readBoss()
            if boss then
                State.sawBoss, State.bossDiedAt = true, nil
                if Saved.done[game.JobId] then
                    Saved.done[game.JobId] = nil
                    Util.saveState()
                end
            elseif boss == false and State.sawBoss and not State.bossDiedAt then
                State.bossDiedAt = os.clock()
                Saved.done[game.JobId] = os.time()
                Util.saveState()
            end

            local pref = type(Saved.priority) == "table" and Saved.priority or nil
            if pref and pref.jobId ~= game.JobId and os.time() - (pref.at or 0) > CONFIG.teleportTimeout then
                Saved.priority = nil
                Util.saveState()
                pref = nil
            end
            local prefHere = pref ~= nil and pref.jobId == game.JobId
            local stayUnder = prefHere and CONFIG.priorityStayUnder or CONFIG.stayUnder

            if not Saved.autoHop then
                return
            elseif game.PlaceId ~= CONFIG.placeId then
                Util.setLog("Sai game/sea, không hop", true)
            elseif Farm.isBusy() then
                -- đang đánh / nhặt rương / cất trái -> tuyệt đối không hop
                return
            elseif State.bossDiedAt then
                local elapsed = os.clock() - State.bossDiedAt
                local fruitPending = Farm.hasPendingFruit()
                if State.chestReward and not fruitPending then
                    App.hop("xong rương & trái")
                elseif elapsed >= CONFIG.afterDeath then
                    App.hop("quá 90s sau boss chết")
                elseif not fruitPending and State.chest and State.chest.goneAt then
                    App.hop("rương đã hết")
                else
                    Util.setLog(string.format("Chờ rương/trái (%ds/90s)", math.floor(elapsed)))
                end
            elseif boss then
                Util.setLog("Đang tìm mục tiêu boss...")
            else
                local text = Services.ReplicatedStorage:GetAttribute("SeaMonsterSpawnText")
                local seconds = Util.clockSeconds(text)
                local zero = text == "UNLEASHED" or seconds == 0
                State.zeroSince = zero and (State.zeroSince or os.clock()) or nil
                if text == nil and os.clock() - State.arrived < 30 then
                    Util.setLog("Chờ game gửi giờ boss...")
                elseif seconds and seconds > 0 and seconds < stayUnder then
                    Util.setLog("Đang chờ boss (" .. Util.formatShort(seconds) .. ")")
                elseif zero and os.clock() - State.zeroSince < 20 then
                    Util.setLog("Tới giờ, chờ boss ra...")
                else
                    if not State.sawBoss and not (seconds and seconds > 0) and not Saved.done[game.JobId] then
                        Saved.done[game.JobId] = os.time()
                        Util.saveState()
                    end
                    App.hop(seconds and "boss còn lâu" or "không có boss")
                end
            end
        end)
        if not ok then
            Util.setLog("Lỗi auto: " .. tostring(err), true)
            task.wait(5)
        end
        task.wait(1)
    end
end)

-- ===== TỰ NHẤN NÚT PLAY KHI MỚI VÀO GAME (treo máy) =====
do
    local GuiService = game:GetService("GuiService")

    local function isShown(object)
        local cur = object
        while cur do
            if cur:IsA("GuiObject") and not cur.Visible then return false end
            if cur:IsA("ScreenGui") then return cur.Enabled end
            cur = cur.Parent
        end
        return false
    end

    local function onScreen(obj)
        local size = obj.AbsoluteSize
        if size.X < 2 or size.Y < 2 then return false end
        local cam = workspace.CurrentCamera
        if not cam then return true end
        local c = obj.AbsolutePosition + size / 2
        return c.X >= 0 and c.Y >= -80 and c.X <= cam.ViewportSize.X and c.Y <= cam.ViewportSize.Y
    end

    -- "play" kể cả khi có thẻ RichText, khoảng trắng, xuống dòng
    local function isPlayWord(text)
        local s = string.lower((string.gsub(text or "", "<[^>]->", "")))
        s = string.gsub(s, "[%s%p]", "")
        return s == "play"
    end

    local function contains(obj, point)
        local p, s = obj.AbsolutePosition, obj.AbsoluteSize
        return point.X >= p.X and point.Y >= p.Y and point.X <= p.X + s.X and point.Y <= p.Y + s.Y
    end

    -- Chữ PLAY có thể nằm trong label con / label đè lên nút: tìm đúng nút bên dưới
    local function buttonFor(label)
        local cur = label
        while cur and not cur:IsA("ScreenGui") do
            if cur:IsA("GuiButton") then return cur end
            cur = cur.Parent
        end
        local parent = label.Parent
        if parent and parent:IsA("GuiObject") then
            local center = label.AbsolutePosition + label.AbsoluteSize / 2
            for _, d in ipairs(parent:GetDescendants()) do
                if d:IsA("GuiButton") and isShown(d) and contains(d, center) then return d end
            end
        end
        return label -- không có GuiButton: chỉ chạm theo toạ độ
    end

    local function findPlayButton()
        local byName = nil
        for _, d in ipairs(PlayerGui:GetDescendants()) do
            if d:IsA("GuiObject") and (not UI.screen or not d:IsDescendantOf(UI.screen))
                and isShown(d) and onScreen(d) then
                if (d:IsA("TextLabel") or d:IsA("TextButton")) and isPlayWord(d.Text) then
                    return buttonFor(d)
                end
                if not byName and d:IsA("GuiButton") then
                    local n = Util.norm(d.Name)
                    if n == "play" or n == "playbutton" or n == "playbtn" then byName = d end
                end
            end
        end
        return byName
    end

    local function center(btn, useInset)
        local pos = btn.AbsolutePosition + btn.AbsoluteSize / 2
        local sg = btn:FindFirstAncestorOfClass("ScreenGui")
        if useInset and sg and not sg.IgnoreGuiInset then
            pos = pos + GuiService:GetGuiInset()
        end
        return pos
    end

    -- Ẩn bảng của script trong lúc chạm, tránh bảng che mất nút PLAY
    local function tapWithCardHidden(tap)
        if UI.screen then UI.screen.Enabled = false end
        task.wait(0.1)
        local ok, err = pcall(tap)
        if UI.screen then UI.screen.Enabled = true end
        if not ok then Util.log("AUTO PLAY lỗi chạm: " .. tostring(err)) end
    end

    local function mouseTap(btn, useInset)
        if not okVim then return end
        tapWithCardHidden(function()
            local p = center(btn, useInset)
            VIM:SendMouseButtonEvent(p.X, p.Y, 0, true, game, 0)
            task.wait(0.1)
            VIM:SendMouseButtonEvent(p.X, p.Y, 0, false, game, 0)
        end)
    end

    -- Mỗi lần thử một cách; executor/máy nào hỗ trợ cách nào thì cách đó ăn
    local methods = {
        { "getconnections", function(btn)
            if not btn:IsA("GuiButton") or type(getconnections) ~= "function" then return end
            local p = center(btn, true)
            for _, name in ipairs({ "Activated", "MouseButton1Click", "MouseButton1Down", "MouseButton1Up", "TouchTap" }) do
                local ok, list = pcall(function() return getconnections(btn[name]) end)
                if ok then
                    for _, conn in ipairs(list) do
                        pcall(function() conn:Fire(p.X, p.Y) end)
                    end
                end
            end
        end },
        { "firesignal", function(btn)
            if not btn:IsA("GuiButton") or type(firesignal) ~= "function" then return end
            for _, name in ipairs({ "MouseButton1Down", "MouseButton1Up", "MouseButton1Click", "Activated" }) do
                pcall(function() firesignal(btn[name]) end)
            end
        end },
        { "chuột", function(btn) mouseTap(btn, true) end },
        { "chuột không inset", function(btn) mouseTap(btn, false) end },
        { "cảm ứng", function(btn)
            if not okVim then return end
            tapWithCardHidden(function()
                local p = center(btn, true)
                VIM:SendTouchEvent(7, 0, p.X, p.Y)
                task.wait(0.1)
                VIM:SendTouchEvent(7, 2, p.X, p.Y)
            end)
        end },
        { "phím Enter", function(btn)
            if not okVim or not btn:IsA("GuiButton") then return end
            local old = btn.Selectable
            btn.Selectable = true
            GuiService.SelectedObject = btn
            task.wait(0.1)
            VIM:SendKeyEvent(true, Enum.KeyCode.Return, false, game)
            task.wait(0.05)
            VIM:SendKeyEvent(false, Enum.KeyCode.Return, false, game)
            task.wait(0.1)
            GuiService.SelectedObject = nil
            if btn.Parent then btn.Selectable = old end
        end },
    }

    local function dumpButtons()
        for _, d in ipairs(PlayerGui:GetDescendants()) do
            if d:IsA("GuiButton") and isShown(d) then
                Util.log("BUTTON " .. d.ClassName .. " " .. d:GetFullName())
            end
        end
        Util.saveLog()
    end

    if CONFIG.autoPlay then
        task.spawn(function()
            if not game:IsLoaded() then game.Loaded:Wait() end
            local deadline = os.clock() + 180 -- máy cloud tải chậm vẫn kịp
            local tries, lastMethod = 0, nil
            while isAlive() and os.clock() < deadline and tries < #methods * 4 do
                local ok, btn = pcall(findPlayButton)
                if ok and btn then
                    local method = methods[tries % #methods + 1]
                    tries = tries + 1
                    lastMethod = method[1]
                    local done, err = pcall(method[2], btn)
                    if not done then Util.log("AUTO PLAY " .. lastMethod .. " lỗi: " .. tostring(err)) end
                    task.wait(1.5)
                elseif tries > 0 then
                    Util.log("AUTO PLAY xong, cách: " .. tostring(lastMethod))
                    Util.saveLog()
                    return
                else
                    task.wait(1)
                end
            end
            if isAlive() then
                Util.log("AUTO PLAY thất bại, số lần thử: " .. tries)
                dumpButtons()
            end
        end)
    end
end

Util.log("START " .. CONFIG.version .. " PlaceVersion=" .. game.PlaceVersion .. " JobId=" .. game.JobId)
