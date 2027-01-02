-- hydra_solo.lua — Script độc lập CHỈ HYDRA (không kết nối web/app/key)
-- Chạy riêng trên executor (Delta / mobile / PC).
-- Tính năng:
--   • Quét server qua GetServerLists (fallback Roblox Public API) theo 5 mốc Hydra < 24h
--   • Lưu queue SV "đúng giờ" local (HydraSolo/state.json), tự xoá sau TTL 2p30
--   • Hop lần lượt từng SV trong queue, hết queue tự quét lại
--   • Retry SV Full (Error 772) chỉnh số lần trên GUI, delay cố định 0.5s
--   • Tự backoff khi gặp Flooded để tránh crash
--   • Tự kiểm tra/nhặt rương Hydra (thử sớm ngay khi loading nếu đã có đảo/rương),
--     auto cất Fruit, auto đánh Hydra (tuỳ chọn)
--   • GUI gọn cho điện thoại + COPY LOG + QOT status

if not game:IsLoaded() then game.Loaded:Wait() end

local CONFIG = {
    version = "v1.1",
    stateDir = "HydraSolo",
    stateFile = "HydraSolo/state.json",
    logFile = "HydraSolo/log.txt",
    -- Nếu muốn queue_on_teleport tự tải lại từ link raw/host của bạn, điền URL vào đây:
    -- (nếu để trống, script sẽ thử dùng readfile("hydra_solo.lua") nếu file tồn tại trong workspace executor)
    -- Tự reload từ raw GitHub khi hop SV (queue_on_teleport)
    scriptUrl = "https://raw.githubusercontent.com/huyll/Rejoin-/main/test1.lua",
    localScriptName = "hydra_solo.lua",

    -- Chỉ giữ 2 mốc đầu (ít lệch giờ nhất): M1 (4h10-4h25) | M2 (8h20-8h35)
    ageWindows = {
        { 15000, 15900, "M1 (4h10-4h25)" },
        { 30000, 30900, "M2 (8h20-8h35)" },
    },

    queueTTL = 150,          -- Tự xoá danh sách SV đã lưu sau 2p30 (150s)
    recentSeconds = 900,     -- Tránh vào lại SV vừa rời trong 15p
    doneSeconds = 3 * 3600,  -- Tránh vào lại SV Hydra đã nhận rương trong 3h
    holdNearSeconds = 600,   -- Mốc "giữ SV chờ" <= 10p (600s) khi bật toggle giữ SV
    defaultStayUnder = 60,   -- Mặc định nếu sắp vào mốc < 60s thì ở lại

    checkChestWait = 2.0,    -- Kiểm tra nhanh 2s cho SV trống để hop tốc độ cao
    rewardWait = 8,          -- Thời gian chờ tăng EXP/Gem/REWARDS sau khi mở rương
    afterDeathWait = 90,     -- Sau khi Hydra chết, tối đa chờ 90s rồi hop
    retryFullDelay = 0.5,    -- Delay cố định khi retry SV Full (Error 772)
    teleportTimeout = 25,
    hopDelay = 1.5,

    placeId = 6381829480,
    listRequest = "GetServerLists",
    serverCreatedAttribute = "ServerCreatedAt",
    hydraNextAttribute = "Hydra",
    bossFolder = "SeaMonster",
    bossName = "HydraSeaKing",
    bossNames = { HydraSeaKing = true, SeaKing = true },
    hydraLastPhase = "Hydra Body",
    hydraIsland = "Sea King Lava",
    islandPrefix = "Legacy Island",
    minBossMaxHealth = 100000,

    -- Combat / Farm
    hoverHeight = 35,
    hoverBack = 10,
    chestRadius = 1500,
    equipDelay = 0.25,
    clickInterval = 0.25,
    skillInterval = 0.6,
    kenKey = "Y",
    busoKey = "T",
    raceKey = "R",
    raceInterval = 12,
    weaponKeys = { "Z", "X", "C", "V", "B" },
    weaponMatch = {
        Melee = { "combat", "blackleg", "rokushiki", "superhuman", "deathstep", "fishmankarate" },
        Sword = { "sword", "saber", "blade", "cutlass", "katana", "bisento", "trident", "shark" },
        Fruit = {},
    },
    storeFruitMatch = { "fruit" },
    storeButtonText = { "store", "collect" },
    storeMaxTries = 2,
    storeRetryDelay = 2.5,
}

local Services = {
    Players = game:GetService("Players"),
    ReplicatedStorage = game:GetService("ReplicatedStorage"),
    HttpService = game:GetService("HttpService"),
    UserInputService = game:GetService("UserInputService"),
    RunService = game:GetService("RunService"),
    TeleportService = game:GetService("TeleportService"),
}

local LP = Services.Players.LocalPlayer
while not LP do task.wait(0.2); LP = Services.Players.LocalPlayer end
local PlayerGui = LP:WaitForChild("PlayerGui")
local okVim, VIM = pcall(function() return game:GetService("VirtualInputManager") end)
local send = request or http_request or (http and http.request) or (syn and syn.request)
local queueFn = queue_on_teleport
    or queueonteleport
    or (syn and syn.queue_on_teleport)
    or (fluxus and fluxus.queue_on_teleport)

-- ===== VÒNG ĐỜI & DỌN DẸP CŨ =====
local globals = (type(getgenv) == "function") and getgenv() or _G
if type(globals.HydraSoloStop) == "function" then
    pcall(globals.HydraSoloStop)
end
local runToken = {}
globals.HydraSoloRun = runToken
globals.HydraSoloQueued = false
local alive = true
local connections = {}

local function isAlive()
    return alive and globals.HydraSoloRun == runToken
end

local function connect(signal, fn)
    local c = signal:Connect(function(...)
        if not isAlive() then return end
        local ok, err = pcall(fn, ...)
        if not ok then warn("[HydraSolo] " .. tostring(err)) end
    end)
    table.insert(connections, c)
    return c
end

pcall(function()
    local roots = { PlayerGui }
    if gethui then table.insert(roots, gethui()) end
    pcall(function() table.insert(roots, game:GetService("CoreGui")) end)
    for _, root in ipairs(roots) do
        local old = root:FindFirstChild("HydraSoloGui")
        if old then old:Destroy() end
    end
end)

-- ===== LOG & STATE LƯU LOCAL =====
local Logs = {}
local MAX_LOGS = 200

local function pushLog(msg)
    local line = string.format("[%s] %s", os.date("%H:%M:%S"), tostring(msg))
    table.insert(Logs, line)
    if #Logs > MAX_LOGS then table.remove(Logs, 1) end
    if type(writefile) == "function" and type(makefolder) == "function" then
        pcall(function()
            if not isfolder or not isfolder(CONFIG.stateDir) then
                pcall(makefolder, CONFIG.stateDir)
            end
            writefile(CONFIG.logFile, table.concat(Logs, "\n"))
        end)
    end
end

local Saved = {
    toggles = {
        autoHop = true,
        autoFight = true,
        holdChest = true,
        autoChest = true,
        autoStore = true,
    },
    retryFullCount = 2,
    queue = {},          -- { { jobId, placeId, age, label, players, maxPlayers, savedAt }, ... }
    queueCreatedAt = 0,  -- os.time() lúc tạo danh sách queue hiện tại
    recent = {},         -- [jobId] = os.time()
    done = {},           -- [jobId] = os.time()
    stats = {
        hops = 0,
        chests = 0,
        lastScanTotal = 0,
        lastScanMatched = 0,
    },
}

local function pruneMaps()
    local now = os.time()
    for id, at in pairs(Saved.recent) do
        if type(at) ~= "number" or now - at >= CONFIG.recentSeconds then
            Saved.recent[id] = nil
        end
    end
    for id, at in pairs(Saved.done) do
        if type(at) ~= "number" or now - at >= CONFIG.doneSeconds then
            Saved.done[id] = nil
        end
    end
    if Saved.queueCreatedAt > 0 and now - Saved.queueCreatedAt >= CONFIG.queueTTL then
        Saved.queue = {}
        Saved.queueCreatedAt = 0
    else
        local kept = {}
        for _, item in ipairs(Saved.queue) do
            if type(item) == "table" and type(item.jobId) == "string"
                and not Saved.recent[item.jobId] and not Saved.done[item.jobId] then
                table.insert(kept, item)
            end
        end
        Saved.queue = kept
    end
end

local function loadState()
    if type(isfile) ~= "function" or type(readfile) ~= "function" then return end
    local ok, exists = pcall(isfile, CONFIG.stateFile)
    if not ok or not exists then return end
    local ok2, raw = pcall(readfile, CONFIG.stateFile)
    if not ok2 or type(raw) ~= "string" or raw == "" then return end
    local ok3, decoded = pcall(Services.HttpService.JSONDecode, Services.HttpService, raw)
    if not ok3 or type(decoded) ~= "table" then return end

    if type(decoded.toggles) == "table" then
        for k, v in pairs(Saved.toggles) do
            if type(decoded.toggles[k]) == "boolean" then Saved.toggles[k] = decoded.toggles[k] end
        end
    end
    if type(decoded.retryFullCount) == "number" then
        Saved.retryFullCount = math.clamp(math.floor(decoded.retryFullCount), 0, 10)
    end
    if type(decoded.queue) == "table" then Saved.queue = decoded.queue end
    if type(decoded.queueCreatedAt) == "number" then Saved.queueCreatedAt = decoded.queueCreatedAt end
    if type(decoded.recent) == "table" then Saved.recent = decoded.recent end
    if type(decoded.done) == "table" then Saved.done = decoded.done end
    if type(decoded.stats) == "table" then
        for k, v in pairs(Saved.stats) do
            if type(decoded.stats[k]) == "number" then Saved.stats[k] = decoded.stats[k] end
        end
    end
    pruneMaps()
end

local function saveState()
    if type(writefile) ~= "function" then return false end
    pruneMaps()
    local ok, err = pcall(function()
        if type(makefolder) == "function" then
            if type(isfolder) ~= "function" or not isfolder(CONFIG.stateDir) then
                pcall(makefolder, CONFIG.stateDir)
            end
        end
        writefile(CONFIG.stateFile, Services.HttpService:JSONEncode(Saved))
    end)
    if not ok then warn("[HydraSolo] saveState: " .. tostring(err)) end
    return ok
end

loadState()

-- ===== TRẠNG THÁI RUNTIME =====
local State = {
    status = "Khởi động...",
    scanning = false,
    hopping = false,
    teleportFailed = nil,
    floodedWait = 0,
    queued = false,
    qotOk = (queueFn ~= nil),
    island = nil,
    chestModel = nil,
    chestOpened = false,
    deathTime = nil,
    deathPos = nil,
    fighting = false,
    storing = false,
    lastKeyPress = 0,
    lastClick = 0,
    lastRace = 0,
    keyIdx = 0,
    storeBlockedUntil = 0,
    minY = nil,
    guiMinimized = false,
}

local function setStatus(text)
    State.status = tostring(text)
end

local function fmtHMS(sec)
    sec = math.max(0, math.floor(tonumber(sec) or 0))
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    local s = sec % 60
    if h > 0 then
        return string.format("%02d:%02d:%02d", h, m, s)
    end
    return string.format("%02d:%02d", m, s)
end

-- ===== QUÉT & KIỂM TRA 5 MỐC HYDRA =====
local function getAgeSeconds()
    local created = Services.ReplicatedStorage:GetAttribute(CONFIG.serverCreatedAttribute)
    if type(created) == "number" then
        return math.max(0, workspace:GetServerTimeNow() - created)
    end
    return nil
end

local function parseClockSeconds(text)
    if type(text) ~= "string" then return nil end
    local s = string.match(text, "^%s*(.-)%s*$") or ""
    local h, m, sec = string.match(s, "^(%d+):(%d+):(%d+)$")
    if h then
        return tonumber(h) * 3600 + tonumber(m) * 60 + tonumber(sec)
    end
    local mm, ss = string.match(s, "^(%d+):(%d+)$")
    if mm then
        return tonumber(mm) * 60 + tonumber(ss)
    end
    return nil
end

local function getRealSpawnSeconds()
    local raw = Services.ReplicatedStorage:GetAttribute("SeaMonsterSpawnText")
    return parseClockSeconds(raw), raw
end

local function matchHydraWindow(age)
    if type(age) ~= "number" then return nil end
    for i, w in ipairs(CONFIG.ageWindows) do
        if age >= w[1] and age <= w[2] then
            return i, w[3]
        end
    end
    return nil
end

local function secondsToNextWindow(age)
    if type(age) ~= "number" then return nil end
    for _, w in ipairs(CONFIG.ageWindows) do
        if age < w[1] then
            return w[1] - age, w[3]
        elseif age >= w[1] and age <= w[2] then
            return 0, w[3]
        end
    end
    return nil
end

local function findHydraIsland()
    local islands = workspace:FindFirstChild("Island")
    if not islands then return nil end
    local hydra = islands:FindFirstChild(CONFIG.hydraIsland)
    if hydra then return hydra end
    for _, item in ipairs(islands:GetChildren()) do
        if string.sub(item.Name, 1, #CONFIG.islandPrefix) == CONFIG.islandPrefix then
            return item
        end
    end
    return nil
end

local function findHydraBoss()
    local folder = workspace:FindFirstChild(CONFIG.bossFolder)
    if not folder then return nil end
    for _, m in ipairs(folder:GetChildren()) do
        if CONFIG.bossNames[m.Name] then
            local hum = m:FindFirstChildOfClass("Humanoid")
            if hum and hum.MaxHealth >= CONFIG.minBossMaxHealth and (
                hum.Health > 0 or (m.Name == CONFIG.bossName and m:GetAttribute("CustomName") ~= CONFIG.hydraLastPhase)
            ) then
                return m, hum
            end
        end
    end
    return nil
end

local function findChestModel()
    local isl = findHydraIsland()
    State.island = isl
    if not isl then return nil end
    local spawner = isl:FindFirstChild("ChestSpawner")
    for _, root in ipairs({ isl, spawner }) do
        if root then
            for _, item in ipairs(root:GetChildren()) do
                if item:IsA("Model") and string.sub(item.Name, -5) == "Chest" then
                    return item
                end
            end
        end
    end
    return nil
end

local function isHydraServerHint()
    if findHydraIsland() then return true end
    if findHydraBoss() then return true end
    if Services.ReplicatedStorage:GetAttribute(CONFIG.hydraNextAttribute) == true then return true end
    return false
end

-- ===== QUEUE_ON_TELEPORT =====
local function queueReload()
    if not queueFn or State.queued or globals.HydraSoloQueued then
        State.qotOk = (queueFn ~= nil)
        return
    end
    local code = nil
    if CONFIG.scriptUrl ~= "" then
        code = 'loadstring(game:HttpGet("' .. CONFIG.scriptUrl .. '"))()'
    elseif type(isfile) == "function" and type(readfile) == "function" then
        local ok, exists = pcall(isfile, CONFIG.localScriptName)
        if ok and exists then
            code = 'loadstring(readfile("' .. CONFIG.localScriptName .. '"))()'
        end
    end
    if not code then
        State.qotOk = false
        return
    end
    local ok = pcall(queueFn, code)
    State.queued = ok
    globals.HydraSoloQueued = ok
    State.qotOk = ok
end

-- ===== QUÉT SERVER & QUẢN LÝ QUEUE =====
local function fetchGameServerList()
    local done, result = false, nil
    task.spawn(function()
        local ok, list = pcall(function()
            local network = require(Services.ReplicatedStorage.Chest.Assets.Modules.Network)
            return network:InvokeServer(CONFIG.listRequest, nil)
        end)
        done = true
        result = (ok and type(list) == "table") and list or nil
    end)
    local started = os.clock()
    while isAlive() and not done and os.clock() - started < 15 do
        task.wait(0.3)
    end
    return result
end

local function fetchPublicList()
    if not send then return nil end
    local ok, result = pcall(function()
        local res = send({
            Method = "GET",
            Url = "https://games.roblox.com/v1/games/" .. game.PlaceId .. "/servers/Public?sortOrder=Asc&limit=100",
        })
        if res.StatusCode ~= 200 then error("HTTP " .. tostring(res.StatusCode)) end
        return Services.HttpService:JSONDecode(res.Body).data
    end)
    return (ok and type(result) == "table") and result or nil
end

local function scanServers()
    if State.scanning then return false end
    State.scanning = true
    setStatus("Đang quét danh sách SV (2 mốc M1-M2)...")
    pushLog("Bắt đầu quét server...")

    local list = fetchGameServerList()
    local nowServer = workspace:GetServerTimeNow()
    local total, matched = 0, {}
    local fallback = {}

    if list then
        total = #list
        local skippedRecent, skippedDone = 0, 0
        local nearM1, nearM2 = nil, nil
        for _, entry in ipairs(list) do
            if type(entry) == "table" and type(entry.JobId) == "string"
                and type(entry.CreatedAt) == "number"
                and (entry.PlaceId or game.PlaceId) == game.PlaceId
                and entry.JobId ~= game.JobId then
                local players = entry.PlayerCount or 0
                local maxP = entry.MaxPlayers or Services.Players.MaxPlayers
                local age = math.max(0, nowServer - entry.CreatedAt)
                local mIdx, mLabel = matchHydraWindow(age)

                -- Theo dõi SV gần nhất với M1/M2 để log chẩn đoán khi 0 SV khớp
                local d1 = math.min(math.abs(age - CONFIG.ageWindows[1][1]), math.abs(age - CONFIG.ageWindows[1][2]))
                if not nearM1 or d1 < nearM1.d then nearM1 = { d = d1, age = age, p = players, m = maxP } end
                if CONFIG.ageWindows[2] then
                    local d2 = math.min(math.abs(age - CONFIG.ageWindows[2][1]), math.abs(age - CONFIG.ageWindows[2][2]))
                    if not nearM2 or d2 < nearM2.d then nearM2 = { d = d2, age = age, p = players, m = maxP } end
                end

                if mIdx then
                    if Saved.done[entry.JobId] then
                        skippedDone = skippedDone + 1
                    elseif Saved.recent[entry.JobId] then
                        skippedRecent = skippedRecent + 1
                    else
                        table.insert(matched, {
                            jobId = entry.JobId,
                            placeId = entry.PlaceId or game.PlaceId,
                            age = age,
                            winIdx = mIdx,
                            label = mLabel,
                            players = players,
                            maxPlayers = maxP,
                            savedAt = os.time(),
                        })
                    end
                else
                    if not Saved.recent[entry.JobId] and not Saved.done[entry.JobId] then
                        table.insert(fallback, {
                            jobId = entry.JobId,
                            placeId = entry.PlaceId or game.PlaceId,
                            age = age,
                            label = "Random",
                            players = players,
                            maxPlayers = maxP,
                            savedAt = os.time(),
                        })
                    end
                end
            end
        end
        if #matched == 0 then
            local extra = {}
            if skippedRecent > 0 then table.insert(extra, "bỏ qua recent:" .. skippedRecent) end
            if skippedDone > 0 then table.insert(extra, "bỏ qua done:" .. skippedDone) end
            if nearM1 then table.insert(extra, string.format("gần M1: %s (%d/%d)", fmtHMS(nearM1.age), nearM1.p, nearM1.m)) end
            if nearM2 then table.insert(extra, string.format("gần M2: %s (%d/%d)", fmtHMS(nearM2.age), nearM2.p, nearM2.m)) end
            if #extra > 0 then
                pushLog("Chẩn đoán: " .. table.concat(extra, " | "))
            end
        end
        -- Ưu tiên SV chưa full trước (>= 2 slot rồi 1 slot), sau đó vẫn giữ SV full để hop/retry
        table.sort(matched, function(a, b)
            local aSlots = a.maxPlayers - a.players
            local bSlots = b.maxPlayers - b.players
            local aOpen = aSlots > 0
            local bOpen = bSlots > 0
            if aOpen ~= bOpen then return aOpen end
            local aFree2 = aSlots >= 2
            local bFree2 = bSlots >= 2
            if aFree2 ~= bFree2 then return aFree2 end
            if a.winIdx ~= b.winIdx then return a.winIdx > b.winIdx end
            return a.age < b.age
        end)
    else
        local pub = fetchPublicList() or {}
        total = #pub
        for _, entry in ipairs(pub) do
            if type(entry) == "table" and type(entry.id) == "string"
                and entry.id ~= game.JobId
                and not Saved.recent[entry.id]
                and not Saved.done[entry.id]
                and (entry.playing or 0) < (entry.maxPlayers or Services.Players.MaxPlayers) then
                table.insert(fallback, {
                    jobId = entry.id,
                    placeId = game.PlaceId,
                    age = 0,
                    label = "Public",
                    players = entry.playing or 0,
                    maxPlayers = entry.maxPlayers or Services.Players.MaxPlayers,
                    savedAt = os.time(),
                })
            end
        end
    end

    Saved.stats.lastScanTotal = total
    Saved.stats.lastScanMatched = #matched
    Saved.queue = matched
    Saved.queueCreatedAt = os.time()
    saveState()
    State.scanning = false

    pushLog(string.format("Quét xong: %d SV | Đúng giờ M1-M2: %d SV", total, #matched))
    setStatus(string.format("Quét %d SV | Đúng giờ: %d", total, #matched))
    return #matched > 0, fallback
end

-- ===== TELEPORT + RETRY FULL 772 (0.5s) =====
local function isFullError(errStr)
    local s = string.lower(tostring(errStr or ""))
    return string.find(s, "772", 1, true) ~= nil
        or string.find(s, "full", 1, true) ~= nil
end

local function isFloodedError(errStr)
    local s = string.lower(tostring(errStr or ""))
    return string.find(s, "flooded", 1, true) ~= nil
end

local function tryTeleportOnce(placeId, jobId, label)
    queueReload()
    State.teleportFailed = nil
    setStatus(label)
    local ok, err = pcall(Services.TeleportService.TeleportToPlaceInstance, Services.TeleportService, placeId, jobId, LP)
    if not ok then
        State.teleportFailed = tostring(err)
    end
    local started = os.clock()
    while isAlive() and not State.teleportFailed and os.clock() - started < CONFIG.teleportTimeout do
        task.wait(0.2)
    end
    if isAlive() and not State.teleportFailed then
        State.teleportFailed = "Timeout"
    end
    return State.teleportFailed
end

local function hopToTarget(target, idx, totalInQueue)
    State.hopping = true
    local maxAttempts = 1 + Saved.retryFullCount
    local failed = nil

    for attempt = 1, maxAttempts do
        if not isAlive() or not Saved.toggles.autoHop then
            State.hopping = false
            return "stopped"
        end
        local shortId = string.sub(target.jobId, 1, 8)
        local lbl = string.format(
            "Hop [%d/%d] %s | %s (%s) lần %d/%d",
            idx, totalInQueue, target.label or "?", shortId,
            fmtHMS(target.age or 0), attempt, maxAttempts
        )
        pushLog(lbl)
        failed = tryTeleportOnce(target.placeId or CONFIG.placeId, target.jobId, lbl)
        if not failed then
            Saved.recent[target.jobId] = os.time()
            Saved.recent[game.JobId] = os.time()
            Saved.stats.hops = Saved.stats.hops + 1
            saveState()
            State.hopping = false
            return "ok"
        end

        if isFloodedError(failed) then
            State.floodedWait = State.floodedWait == 0 and 6 or math.min(State.floodedWait * 2, 30)
            pushLog("Flooded -> chờ " .. State.floodedWait .. "s")
            for left = State.floodedWait, 1, -1 do
                if not isAlive() or not Saved.toggles.autoHop then break end
                setStatus(string.format("Flooded! Chờ %ds rồi tiếp tục...", left))
                task.wait(1)
            end
            State.hopping = false
            return "flooded"
        elseif isFullError(failed) and attempt < maxAttempts then
            pushLog(string.format("SV Full (772) -> retry sau %.1fs (%d/%d)", CONFIG.retryFullDelay, attempt, Saved.retryFullCount))
            setStatus(string.format("SV Full (772) -> thử lại sau %.1fs (%d/%d)...", CONFIG.retryFullDelay, attempt, Saved.retryFullCount))
            task.wait(CONFIG.retryFullDelay)
        else
            break
        end
    end

    State.floodedWait = 0
    Saved.recent[target.jobId] = os.time()
    saveState()
    pushLog("Bỏ qua SV " .. string.sub(target.jobId, 1, 8) .. " lỗi: " .. tostring(failed))
    State.hopping = false
    return "failed"
end

connect(Services.TeleportService.TeleportInitFailed, function(who, result)
    if who == LP then
        State.teleportFailed = tostring(result)
    end
end)

-- ===== CHEST / FRUIT / COMBAT =====
local chestTried = setmetatable({}, { __mode = "k" })
local storeTried = setmetatable({}, { __mode = "k" })
local noclipped = {}

local function getChar()
    local c = LP.Character
    if not c then return nil end
    local hum = c:FindFirstChildOfClass("Humanoid")
    local root = c:FindFirstChild("HumanoidRootPart")
    if hum and root and hum.Health > 0 then return c, hum, root end
    return nil
end

local function restoreCollisions()
    for part, orig in pairs(noclipped) do
        if part and part.Parent then
            pcall(function() part.CanCollide = orig end)
        end
        noclipped[part] = nil
    end
end

local function setNoclip(char)
    for _, p in ipairs(char:GetDescendants()) do
        if p:IsA("BasePart") and p.CanCollide and noclipped[p] == nil then
            noclipped[p] = true
            p.CanCollide = false
        end
    end
end

local function pressKey(name)
    if not isAlive() or not okVim or Services.UserInputService:GetFocusedTextBox() then return end
    task.spawn(function()
        pcall(function()
            local code = Enum.KeyCode[name]
            VIM:SendKeyEvent(true, code, false, game)
            task.wait(0.05)
            VIM:SendKeyEvent(false, code, false, game)
        end)
    end)
end

local function usePromptOrDetector(inst, root)
    if not inst or not inst.Parent then return false end
    if inst:IsA("ProximityPrompt") then
        local ok = pcall(function()
            if type(fireproximityprompt) == "function" then
                fireproximityprompt(inst)
            else
                inst:InputHoldBegin()
                task.wait((inst.HoldDuration or 0) + 0.1)
                if inst.Parent then inst:InputHoldEnd() end
            end
        end)
        return ok
    elseif inst:IsA("ClickDetector") and type(fireclickdetector) == "function" then
        return pcall(fireclickdetector, inst)
    elseif inst:IsA("TouchTransmitter") and type(firetouchinterest) == "function" and root then
        local part = inst.Parent
        if part and part:IsA("BasePart") then
            return pcall(function()
                firetouchinterest(root, part, 0)
                task.wait()
                if part.Parent and root.Parent then firetouchinterest(root, part, 1) end
            end)
        end
    end
    return false
end

local function tryOpenChestNow(allowEarlyNoChar)
    local chest = findChestModel()
    State.chestModel = chest
    if not chest then return false end

    local _, _, root = getChar()
    -- Bay sát tới rương trước khi mở để server chấp nhận tương tác
    if root then
        local okPos, pos = pcall(function() return chest:GetPivot().Position end)
        if okPos and typeof(pos) == "Vector3" then
            pcall(function()
                root.CFrame = CFrame.new(pos + Vector3.new(0, 4, 0))
                root.AssemblyLinearVelocity = Vector3.zero
            end)
            task.wait(0.15)
        end
    end

    local openedAny = false
    for _, d in ipairs(chest:GetDescendants()) do
        if (chestTried[d] or 0) < 5 then
            if d:IsA("ProximityPrompt") or d:IsA("ClickDetector") or (d:IsA("TouchTransmitter") and root) then
                chestTried[d] = (chestTried[d] or 0) + 1
                if usePromptOrDetector(d, root) then
                    openedAny = true
                end
            end
        end
    end

    if openedAny then
        State.chestOpened = true
        Saved.stats.chests = Saved.stats.chests + 1
        Saved.done[game.JobId] = os.time()
        saveState()
        pushLog("Đã mở rương: " .. chest.Name .. (allowEarlyNoChar and " (early)" or ""))
        setStatus("Đang mở rương " .. chest.Name .. "...")
    end
    return openedAny
end

local function isFruitTool(tool)
    if not tool or not tool:IsA("Tool") then return false end
    local lname = string.lower(tool.Name)
    for _, kw in ipairs(CONFIG.storeFruitMatch) do
        if string.find(lname, kw, 1, true) then
            return true
        end
    end
    return false
end

local function visibleButtons()
    local map = {}
    for _, d in ipairs(PlayerGui:GetDescendants()) do
        if (d:IsA("TextButton") or d:IsA("ImageButton")) and d.Visible then
            map[d] = true
        end
    end
    return map
end

local function btnTextLower(b)
    local t = ""
    if b:IsA("TextButton") then t = t .. " " .. tostring(b.Text or "") end
    local lbl = b:FindFirstChildOfClass("TextLabel")
    if lbl then t = t .. " " .. tostring(lbl.Text or "") end
    return string.lower(t)
end

local function findStoreBtn(before)
    for _, d in ipairs(PlayerGui:GetDescendants()) do
        if (d:IsA("TextButton") or d:IsA("ImageButton")) and d.Visible and not before[d] then
            local txt = btnTextLower(d)
            if not string.find(txt, "eat", 1, true) and not string.find(txt, "drop", 1, true) then
                for _, kw in ipairs(CONFIG.storeButtonText) do
                    if string.find(txt, kw, 1, true) then
                        return d
                    end
                end
            end
        end
    end
    return nil
end

local function tryStoreFruits()
    if not Saved.toggles.autoStore or State.storing or os.clock() < State.storeBlockedUntil then return end
    local c, hum = getChar()
    if not c or not hum then return end
    local bp = LP:FindFirstChildOfClass("Backpack")
    if not bp then return end

    for _, container in ipairs({ bp, c }) do
        for _, tool in ipairs(container:GetChildren()) do
            if isFruitTool(tool) and (storeTried[tool] or 0) < CONFIG.storeMaxTries then
                State.storing = true
                storeTried[tool] = (storeTried[tool] or 0) + 1
                setStatus("Đang cất Fruit: " .. tool.Name)
                pushLog("Thử cất Fruit: " .. tool.Name)
                local before = visibleButtons()
                pcall(function() hum:EquipTool(tool) end)
                task.wait(CONFIG.equipDelay)
                pcall(function() tool:Activate() end)
                local btn = nil
                local start = os.clock()
                while isAlive() and not btn and os.clock() - start < 3 do
                    task.wait(0.25)
                    btn = findStoreBtn(before)
                end
                if btn then
                    if type(firesignal) == "function" then
                        pcall(firesignal, btn.MouseButton1Click)
                        pcall(firesignal, btn.Activated)
                    end
                    task.wait(0.6)
                    if tool.Parent ~= bp and tool.Parent ~= c then
                        pushLog("Đã cất Fruit: " .. tool.Name)
                    end
                else
                    State.storeBlockedUntil = os.clock() + 5
                    pushLog("Không thấy nút cất cho: " .. tool.Name)
                end
                pcall(function() hum:UnequipTools() end)
                State.storing = false
                return
            end
        end
    end
end

local function combatStep()
    if not Saved.toggles.autoFight then
        State.fighting = false
        restoreCollisions()
        return false
    end
    local boss, bHum = findHydraBoss()
    if not boss or not bHum then
        if State.fighting then
            State.fighting = false
            State.deathTime = os.clock()
            restoreCollisions()
        end
        return false
    end

    local c, hum, root = getChar()
    if not c or not hum or not root then return true end
    local bRoot = boss:FindFirstChild("HumanoidRootPart") or boss.PrimaryPart
    if not bRoot then return true end

    State.fighting = true
    State.deathPos = bRoot.Position
    if not State.minY then State.minY = root.Position.Y end
    setNoclip(c)

    local targetPos = bRoot.Position + Vector3.new(0, CONFIG.hoverHeight, CONFIG.hoverBack)
    if targetPos.Y < State.minY then
        targetPos = Vector3.new(targetPos.X, State.minY, targetPos.Z)
    end
    root.CFrame = CFrame.new(targetPos, bRoot.Position)
    root.AssemblyLinearVelocity = Vector3.zero

    -- Equip vũ khí đầu tiên tìm thấy
    local equipped = c:FindFirstChildOfClass("Tool")
    if not equipped then
        local bp = LP:FindFirstChildOfClass("Backpack")
        if bp then
            for _, t in ipairs(bp:GetChildren()) do
                if t:IsA("Tool") and not isFruitTool(t) then
                    pcall(function() hum:EquipTool(t) end)
                    equipped = t
                    break
                end
            end
        end
    end

    local now = os.clock()
    if equipped and now - State.lastClick >= CONFIG.clickInterval then
        State.lastClick = now
        pcall(function() equipped:Activate() end)
    end
    if now - State.lastKeyPress >= CONFIG.skillInterval then
        State.lastKeyPress = now
        State.keyIdx = (State.keyIdx % #CONFIG.weaponKeys) + 1
        pressKey(CONFIG.weaponKeys[State.keyIdx])
    end
    if now - State.lastRace >= CONFIG.raceInterval then
        State.lastRace = now
        pressKey(CONFIG.raceKey)
    end

    setStatus(string.format("Đang đánh Hydra (%.0f%%)", (bHum.Health / math.max(1, bHum.MaxHealth)) * 100))
    return true
end

-- ===== GUI (GIỐNG PHONG CÁCH VIDEO 1, TỐI ƯU MOBILE) =====
local UI = {}
do
    local gui = Instance.new("ScreenGui")
    gui.Name = "HydraSoloGui"
    gui.ResetOnSpawn = false
    gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    local parent = (gethui and gethui()) or PlayerGui
    gui.Parent = parent
    UI.gui = gui

    local frame = Instance.new("Frame")
    frame.Size = UDim2.new(0, 310, 0, 360)
    frame.Position = UDim2.new(0, 12, 0.5, -180)
    frame.BackgroundColor3 = Color3.fromRGB(22, 24, 34)
    frame.BorderSizePixel = 0
    frame.Active = true
    frame.Draggable = true
    frame.Parent = gui
    Instance.new("UICorner", frame).CornerRadius = UDim.new(0, 10)
    local stroke = Instance.new("UIStroke", frame)
    stroke.Color = Color3.fromRGB(215, 65, 95)
    stroke.Thickness = 1.5
    UI.frame = frame

    -- Header
    local header = Instance.new("Frame")
    header.Size = UDim2.new(1, 0, 0, 32)
    header.BackgroundColor3 = Color3.fromRGB(30, 33, 48)
    header.BorderSizePixel = 0
    header.Parent = frame
    Instance.new("UICorner", header).CornerRadius = UDim.new(0, 10)

    local title = Instance.new("TextLabel")
    title.Size = UDim2.new(1, -68, 1, 0)
    title.Position = UDim2.new(0, 10, 0, 0)
    title.BackgroundTransparency = 1
    title.Text = "HYDRA SOLO HOP " .. CONFIG.version .. " (0.5S)"
    title.TextColor3 = Color3.fromRGB(255, 220, 130)
    title.Font = Enum.Font.GothamBold
    title.TextSize = 12
    title.TextXAlignment = Enum.TextXAlignment.Left
    title.Parent = header

    local btnMin = Instance.new("TextButton")
    btnMin.Size = UDim2.new(0, 26, 0, 22)
    btnMin.Position = UDim2.new(1, -58, 0.5, -11)
    btnMin.BackgroundColor3 = Color3.fromRGB(58, 62, 86)
    btnMin.Text = "-"
    btnMin.TextColor3 = Color3.new(1, 1, 1)
    btnMin.Font = Enum.Font.GothamBold
    btnMin.TextSize = 14
    btnMin.Parent = header
    Instance.new("UICorner", btnMin).CornerRadius = UDim.new(0, 5)

    local btnClose = Instance.new("TextButton")
    btnClose.Size = UDim2.new(0, 26, 0, 22)
    btnClose.Position = UDim2.new(1, -28, 0.5, -11)
    btnClose.BackgroundColor3 = Color3.fromRGB(190, 55, 65)
    btnClose.Text = "X"
    btnClose.TextColor3 = Color3.new(1, 1, 1)
    btnClose.Font = Enum.Font.GothamBold
    btnClose.TextSize = 12
    btnClose.Parent = header
    Instance.new("UICorner", btnClose).CornerRadius = UDim.new(0, 5)

    -- Body
    local body = Instance.new("Frame")
    body.Size = UDim2.new(1, -16, 1, -40)
    body.Position = UDim2.new(0, 8, 0, 36)
    body.BackgroundTransparency = 1
    body.Parent = frame
    UI.body = body

    local infoLbl = Instance.new("TextLabel")
    infoLbl.Size = UDim2.new(1, 0, 0, 66)
    infoLbl.BackgroundTransparency = 1
    infoLbl.TextColor3 = Color3.fromRGB(220, 225, 240)
    infoLbl.Font = Enum.Font.Code
    infoLbl.TextSize = 11
    infoLbl.TextWrapped = true
    infoLbl.TextXAlignment = Enum.TextXAlignment.Left
    infoLbl.TextYAlignment = Enum.TextYAlignment.Top
    infoLbl.Text = "Đang tải..."
    infoLbl.Parent = body
    UI.info = infoLbl

    local function makeBtn(y, h, xScale, wScale, bg, text)
        local b = Instance.new("TextButton")
        b.Size = UDim2.new(wScale, -4, 0, h)
        b.Position = UDim2.new(xScale, 2, 0, y)
        b.BackgroundColor3 = bg
        b.Text = text
        b.TextColor3 = Color3.new(1, 1, 1)
        b.Font = Enum.Font.GothamBold
        b.TextSize = 11
        b.AutoButtonColor = true
        b.Parent = body
        Instance.new("UICorner", b).CornerRadius = UDim.new(0, 7)
        return b
    end

    local bHop = makeBtn(72, 32, 0, 1, Color3.fromRGB(34, 130, 82), "AUTO HOP HYDRA (2 MỐC M1-M2): ON")
    local bFight = makeBtn(110, 30, 0, 1, Color3.fromRGB(165, 50, 58), "AUTO ĐÁNH HYDRA: ON")
    local bHold = makeBtn(146, 30, 0, 1, Color3.fromRGB(158, 118, 42), "Hydra LIVE / <=10p: GIỮ SV CHỜ (ON)")
    local bChest = makeBtn(182, 30, 0, 0.5, Color3.fromRGB(36, 120, 148), "AUTO NHẶT RƯƠNG: ON")
    local bStore = makeBtn(182, 30, 0.5, 0.5, Color3.fromRGB(110, 62, 165), "AUTO CẤT FRUIT: ON")

    -- Row retry SV Full
    local retryBar = Instance.new("Frame")
    retryBar.Size = UDim2.new(1, -4, 0, 30)
    retryBar.Position = UDim2.new(0, 2, 0, 218)
    retryBar.BackgroundColor3 = Color3.fromRGB(36, 40, 58)
    retryBar.Parent = body
    Instance.new("UICorner", retryBar).CornerRadius = UDim.new(0, 7)

    local bMinus = Instance.new("TextButton")
    bMinus.Size = UDim2.new(0, 34, 1, -6)
    bMinus.Position = UDim2.new(0, 4, 0, 3)
    bMinus.BackgroundColor3 = Color3.fromRGB(60, 65, 92)
    bMinus.Text = "-"
    bMinus.TextColor3 = Color3.new(1, 1, 1)
    bMinus.Font = Enum.Font.GothamBold
    bMinus.TextSize = 14
    bMinus.Parent = retryBar
    Instance.new("UICorner", bMinus).CornerRadius = UDim.new(0, 5)

    local retryLbl = Instance.new("TextLabel")
    retryLbl.Size = UDim2.new(1, -84, 1, 0)
    retryLbl.Position = UDim2.new(0, 42, 0, 0)
    retryLbl.BackgroundTransparency = 1
    retryLbl.TextColor3 = Color3.fromRGB(235, 238, 250)
    retryLbl.Font = Enum.Font.GothamSemibold
    retryLbl.TextSize = 11
    retryLbl.Parent = retryBar

    local bPlus = Instance.new("TextButton")
    bPlus.Size = UDim2.new(0, 34, 1, -6)
    bPlus.Position = UDim2.new(1, -38, 0, 3)
    bPlus.BackgroundColor3 = Color3.fromRGB(60, 65, 92)
    bPlus.Text = "+"
    bPlus.TextColor3 = Color3.new(1, 1, 1)
    bPlus.Font = Enum.Font.GothamBold
    bPlus.TextSize = 14
    bPlus.Parent = retryBar
    Instance.new("UICorner", bPlus).CornerRadius = UDim.new(0, 5)

    local bScan = makeBtn(254, 28, 0, 0.5, Color3.fromRGB(52, 84, 150), "QUÉT LẠI NGAY")
    local bCopy = makeBtn(254, 28, 0.5, 0.5, Color3.fromRGB(64, 68, 88), "COPY LOG")

    local ttlLbl = Instance.new("TextLabel")
    ttlLbl.Size = UDim2.new(1, 0, 0, 22)
    ttlLbl.Position = UDim2.new(0, 0, 0, 288)
    ttlLbl.BackgroundTransparency = 1
    ttlLbl.TextColor3 = Color3.fromRGB(165, 175, 200)
    ttlLbl.Font = Enum.Font.Code
    ttlLbl.TextSize = 11
    ttlLbl.Text = "Tự xoá SV (2p30): --:--"
    ttlLbl.Parent = body

    local function syncBtnColors()
        bHop.Text = "AUTO HOP HYDRA (2 MỐC M1-M2): " .. (Saved.toggles.autoHop and "ON" or "OFF")
        bHop.BackgroundColor3 = Saved.toggles.autoHop and Color3.fromRGB(34, 130, 82) or Color3.fromRGB(70, 74, 88)

        bFight.Text = "AUTO ĐÁNH HYDRA: " .. (Saved.toggles.autoFight and "ON" or "OFF")
        bFight.BackgroundColor3 = Saved.toggles.autoFight and Color3.fromRGB(165, 50, 58) or Color3.fromRGB(70, 74, 88)

        bHold.Text = "Hydra LIVE / <=10p: GIỮ SV CHỜ (" .. (Saved.toggles.holdChest and "ON" or "OFF") .. ")"
        bHold.BackgroundColor3 = Saved.toggles.holdChest and Color3.fromRGB(158, 118, 42) or Color3.fromRGB(70, 74, 88)

        bChest.Text = "AUTO NHẶT RƯƠNG: " .. (Saved.toggles.autoChest and "ON" or "OFF")
        bChest.BackgroundColor3 = Saved.toggles.autoChest and Color3.fromRGB(36, 120, 148) or Color3.fromRGB(70, 74, 88)

        bStore.Text = "AUTO CẤT FRUIT: " .. (Saved.toggles.autoStore and "ON" or "OFF")
        bStore.BackgroundColor3 = Saved.toggles.autoStore and Color3.fromRGB(110, 62, 165) or Color3.fromRGB(70, 74, 88)

        retryLbl.Text = string.format("Thử Join lại SV Full: %dx (Cố định %.1fs)", Saved.retryFullCount, CONFIG.retryFullDelay)
    end
    syncBtnColors()

    bHop.MouseButton1Click:Connect(function()
        Saved.toggles.autoHop = not Saved.toggles.autoHop
        saveState(); syncBtnColors()
    end)
    bFight.MouseButton1Click:Connect(function()
        Saved.toggles.autoFight = not Saved.toggles.autoFight
        if not Saved.toggles.autoFight then restoreCollisions() end
        saveState(); syncBtnColors()
    end)
    bHold.MouseButton1Click:Connect(function()
        Saved.toggles.holdChest = not Saved.toggles.holdChest
        saveState(); syncBtnColors()
    end)
    bChest.MouseButton1Click:Connect(function()
        Saved.toggles.autoChest = not Saved.toggles.autoChest
        saveState(); syncBtnColors()
    end)
    bStore.MouseButton1Click:Connect(function()
        Saved.toggles.autoStore = not Saved.toggles.autoStore
        saveState(); syncBtnColors()
    end)
    bMinus.MouseButton1Click:Connect(function()
        Saved.retryFullCount = math.max(0, Saved.retryFullCount - 1)
        saveState(); syncBtnColors()
    end)
    bPlus.MouseButton1Click:Connect(function()
        Saved.retryFullCount = math.min(10, Saved.retryFullCount + 1)
        saveState(); syncBtnColors()
    end)
    bScan.MouseButton1Click:Connect(function()
        task.spawn(function() scanServers() end)
    end)
    bCopy.MouseButton1Click:Connect(function()
        local txt = table.concat(Logs, "\n")
        if type(setclipboard) == "function" then
            pcall(setclipboard, txt)
            bCopy.Text = "ĐÃ COPY!"
            task.delay(1.2, function() if bCopy.Parent then bCopy.Text = "COPY LOG" end end)
        end
    end)
    btnMin.MouseButton1Click:Connect(function()
        State.guiMinimized = not State.guiMinimized
        body.Visible = not State.guiMinimized
        frame.Size = State.guiMinimized and UDim2.new(0, 310, 0, 32) or UDim2.new(0, 310, 0, 360)
    end)
    btnClose.MouseButton1Click:Connect(function()
        if globals.HydraSoloStop then globals.HydraSoloStop() end
    end)

    function UI.refresh()
        local age = getAgeSeconds()
        local spawnSec, rawSpawn = getRealSpawnSeconds()
        local hasBoss = findHydraBoss() ~= nil
        local hasChest = findChestModel() ~= nil
        local hydraFlag = Services.ReplicatedStorage:GetAttribute(CONFIG.hydraNextAttribute) == true
        local hydraText = hasBoss and "ĐANG SỐNG"
            or (hasChest and "CÓ RƯƠNG"
            or (hydraFlag and "HYDRA" or "CHƯA CÓ"))
        local seaText = (hasBoss or hasChest) and "UNLEASHED"
            or (spawnSec and fmtHMS(spawnSec) or (type(rawSpawn) == "string" and rawSpawn ~= "" and rawSpawn or "--:--"))
        local ageText = age and fmtHMS(age) or "--:--"
        local ttlLeft = 0
        if Saved.queueCreatedAt > 0 then
            ttlLeft = math.max(0, CONFIG.queueTTL - (os.time() - Saved.queueCreatedAt))
        end

        infoLbl.Text = string.format(
            "Hydra: %s | Sea: %s | Tuổi: %s\nTrạng thái: %s\nQuét SV: %d | Đúng giờ: %d | Queue: %d\nRương: %d | Hop: %d (QOT:%s)",
            hydraText, seaText, ageText, State.status,
            Saved.stats.lastScanTotal, Saved.stats.lastScanMatched, #Saved.queue,
            Saved.stats.chests, Saved.stats.hops, State.qotOk and "OK" or "NO"
        )
        ttlLbl.Text = string.format("Tự xoá SV (2p30): %s", Saved.queueCreatedAt > 0 and fmtHMS(ttlLeft) or "--:--")
    end
end

-- ===== HÀM DỪNG SẠCH =====
globals.HydraSoloStop = function()
    alive = false
    restoreCollisions()
    for _, c in ipairs(connections) do
        pcall(function() c:Disconnect() end)
    end
    connections = {}
    if UI.gui and UI.gui.Parent then
        pcall(function() UI.gui:Destroy() end)
    end
    globals.HydraSoloStop = nil
end

-- ===== VÒNG LẶP CẬP NHẬT UI =====
task.spawn(function()
    while isAlive() do
        pcall(UI.refresh)
        task.wait(0.25)
    end
end)

-- ===== LUỒNG CHÍNH (EARLY CHEST CHECK -> COMBAT/CHEST/STORE -> HOP QUEUE) =====
task.spawn(function()
    pushLog("HydraSolo " .. CONFIG.version .. " đã khởi động tại JobId: " .. string.sub(game.JobId, 1, 8))

    -- Kiểm tra nhanh 2s sau khi vào SV (cả Sea King & Hydra); nếu có đảo/rương thì mở ngay
    local checkStart = os.clock()
    while isAlive() and os.clock() - checkStart < CONFIG.checkChestWait do
        if Saved.toggles.autoChest then
            local left = math.max(0, CONFIG.checkChestWait - (os.clock() - checkStart))
            setStatus(string.format("Quét nhanh rương SK/Hydra (%.1fs)...", left))
            if tryOpenChestNow(true) then
                local rStart = os.clock()
                while isAlive() and os.clock() - rStart < CONFIG.rewardWait do
                    setStatus(string.format("Đã mở rương! Chờ nhận EXP/Gem (%.1fs/%ds)...", os.clock() - rStart, CONFIG.rewardWait))
                    task.wait(0.3)
                end
                if Saved.toggles.autoStore then tryStoreFruits() end
                break
            end
        end
        if findHydraBoss() then break end
        task.wait(0.2)
    end

    -- Vòng lặp chính
    while isAlive() do
        pruneMaps()

        local handled = false

        -- 1. Có Hydra đang sống -> ở lại đánh
        if findHydraBoss() and combatStep() then
            task.wait(0.1)
            handled = true
        end

        if not handled then
            -- 2. Có rương Hydra -> mở rương & chờ reward
            if Saved.toggles.autoChest and not State.chestOpened and findChestModel() then
                if tryOpenChestNow(false) then
                    local rStart = os.clock()
                    while isAlive() and os.clock() - rStart < CONFIG.rewardWait do
                        setStatus(string.format("Đang mở rương chờ REWARDS (%.1fs/%ds)...", os.clock() - rStart, CONFIG.rewardWait))
                        task.wait(0.3)
                    end
                end
            end

            -- 3. Cất fruit nếu có
            if Saved.toggles.autoStore then
                tryStoreFruits()
            end

            -- 4. Nếu vừa giết Hydra xong -> chờ tối đa afterDeathWait để ăn rương rồi mới hop
            if State.deathTime and os.clock() - State.deathTime < CONFIG.afterDeathWait and not State.chestOpened then
                setStatus(string.format("Hydra chết -> chờ rương (%.0fs)", CONFIG.afterDeathWait - (os.clock() - State.deathTime)))
                task.wait(0.5)
                handled = true
            end
        end

        if not handled then
            -- 5. Chỉ giữ SV nếu thực sự là Hydra VÀ đồng hồ game thật (SeaMonsterSpawnText) <= holdLimit
            local spawnSec = getRealSpawnSeconds()
            local holdLimit = Saved.toggles.holdChest and CONFIG.holdNearSeconds or CONFIG.defaultStayUnder
            if isHydraServerHint() and spawnSec ~= nil and spawnSec <= holdLimit and not Saved.done[game.JobId] then
                setStatus(string.format("Giữ SV chờ Hydra (Sea còn %s)", fmtHMS(spawnSec)))
                task.wait(1)
                handled = true
            end
        end

        if not handled then
            -- 6. Nếu tắt Auto Hop thì đứng chờ
            if not Saved.toggles.autoHop then
                setStatus("Auto Hop đang TẮT")
                task.wait(0.5)
                handled = true
            end
        end

        if not handled then
            -- 7. TUYỆT ĐỐI CHỈ HOP SV TRONG M1/M2; không có SV khớp thì chờ 3s rồi quét lại
            if #Saved.queue == 0 then
                local okScan = scanServers()
                if not okScan or #Saved.queue == 0 then
                    setStatus("Chưa có SV trong M1/M2 -> chờ 3s quét lại (không hop bừa)...")
                    task.wait(3)
                    handled = true
                end
            end

            if not handled and #Saved.queue > 0 then
                local totalQ = #Saved.queue
                local target = table.remove(Saved.queue, 1)
                saveState()
                -- Chốt an toàn: chỉ hop nếu tuổi SV thực sự nằm trong M1 hoặc M2
                if type(target) == "table" and matchHydraWindow(target.age) then
                    local res = hopToTarget(target, 1, totalQ)
                    if res == "ok" then
                        task.wait(3)
                    else
                        task.wait(CONFIG.hopDelay)
                    end
                else
                    setStatus("Bỏ qua SV ngoài M1/M2...")
                    task.wait(0.2)
                end
            end
        end
    end
end)
