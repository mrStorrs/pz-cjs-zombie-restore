CJSZombieRestore = CJSZombieRestore or {}

CJSZombieRestore.version = "0.2.0"

local MOD_ID = "cjsZombieRestore"

local defaults = {
    cap = 200,
    densityDivisor = 16,
    densityScale = 0.45,
    spawnPerBatch = 6,
    ticksBetweenBatches = 15,
    minPlayerDistance = 14,
    excludePlayerFloor = true,
    avoidVisible = true,
    avoidOnScreen = false,
    sittingChance = 18,
}

local activeQueue = nil
local tickCounter = 0
local tickHooked = false

local function log(message)
    print("[" .. MOD_ID .. "] " .. tostring(message))
end

local function cloneDefaults()
    local result = {}
    for key, value in pairs(defaults) do
        result[key] = value
    end
    return result
end

local function mergeOptions(capOverride, opts)
    if type(capOverride) == "table" and opts == nil then
        opts = capOverride
        capOverride = nil
    end

    local result = cloneDefaults()
    if type(opts) == "table" then
        for key, value in pairs(opts) do
            result[key] = value
        end
    end

    if result.includePlayerFloor ~= nil then
        result.excludePlayerFloor = not result.includePlayerFloor
    end

    local cap = tonumber(capOverride)
    if cap then
        result.cap = math.max(0, math.floor(cap))
    end

    if result.target then
        result.target = math.max(0, math.floor(tonumber(result.target) or 0))
    end

    result.cap = math.max(0, math.floor(tonumber(result.cap) or defaults.cap))
    result.spawnPerBatch = math.max(1, math.floor(tonumber(result.spawnPerBatch) or defaults.spawnPerBatch))
    result.ticksBetweenBatches = math.max(1, math.floor(tonumber(result.ticksBetweenBatches) or defaults.ticksBetweenBatches))
    result.minPlayerDistance = math.max(0, tonumber(result.minPlayerDistance) or defaults.minPlayerDistance)
    result.densityDivisor = math.max(1, tonumber(result.densityDivisor) or defaults.densityDivisor)
    result.densityScale = math.max(0, tonumber(result.densityScale) or defaults.densityScale)
    result.sittingChance = math.max(0, math.min(100, math.floor(tonumber(result.sittingChance) or defaults.sittingChance)))

    return result
end

local function safeCall(fn, fallback)
    local ok, value = pcall(fn)
    if ok then return value end
    return fallback
end

local function listSize(list)
    if not list then return 0 end
    return safeCall(function() return list:size() end, 0) or 0
end

local function listGet(list, index)
    return safeCall(function() return list:get(index) end, nil)
end

local function playerAt(index)
    local playerIndex = tonumber(index) or 0
    local player = nil

    if getSpecificPlayer then
        player = getSpecificPlayer(playerIndex)
    end

    if not player and getPlayer then
        player = getPlayer()
    end

    return player
end

local function allPlayers()
    local players = {}

    if IsoPlayer and IsoPlayer.getPlayers then
        local playerList = IsoPlayer:getPlayers()
        for i = 0, listSize(playerList) - 1 do
            local player = listGet(playerList, i)
            if player and not player:isDead() then
                players[#players + 1] = player
            end
        end
    end

    if #players == 0 then
        local player = playerAt(0)
        if player and not player:isDead() then
            players[#players + 1] = player
        end
    end

    return players
end

local function distance2d(ax, ay, bx, by)
    local dx = ax - bx
    local dy = ay - by
    return math.sqrt(dx * dx + dy * dy)
end

local function squareKey(square)
    return tostring(square:getX()) .. "," .. tostring(square:getY()) .. "," .. tostring(square:getZ())
end

local function floorKey(z)
    return tostring(math.floor(tonumber(z) or 0))
end

local function addFloorCount(stats, z, key)
    local f = floorKey(z)
    stats.floors[f] = stats.floors[f] or {
        indoor = 0,
        spawnable = 0,
        safe = 0,
        existing = 0,
        queued = 0,
    }
    stats.floors[f][key] = stats.floors[f][key] + 1
end

local function getBuildingDefFromSquare(square)
    if not square then return nil end

    local building = safeCall(function() return square:getBuilding() end, nil)
    if building then
        local def = safeCall(function() return building:getDef() end, nil)
        if def then return def end
    end

    local room = safeCall(function() return square:getRoom() end, nil)
    if room then
        building = safeCall(function() return room:getBuilding() end, nil)
        if building then
            return safeCall(function() return building:getDef() end, nil)
        end
    end

    return nil
end

local function getBuildingDefFromPlayer(player)
    local def = safeCall(function() return player:getCurrentBuildingDef() end, nil)
    if def then return def end

    local square = safeCall(function() return player:getCurrentSquare() end, nil) or safeCall(function() return player:getSquare() end, nil)
    return getBuildingDefFromSquare(square)
end

local function defContainsSquare(def, square)
    if not def or not square then return false end

    local building = safeCall(function() return square:getBuilding() end, nil)
    if building then
        local squareDef = safeCall(function() return building:getDef() end, nil)
        if squareDef == def then return true end
    end

    local x = square:getX()
    local y = square:getY()
    local z = square:getZ()
    local minZ = safeCall(function() return def:getMinLevel() end, 0) or 0
    local maxZ = safeCall(function() return def:getMaxLevel() end, 0) or 0
    local x1 = safeCall(function() return def:getX() end, 0) or 0
    local y1 = safeCall(function() return def:getY() end, 0) or 0
    local x2 = safeCall(function() return def:getX2() end, 0) or 0
    local y2 = safeCall(function() return def:getY2() end, 0) or 0

    return x >= x1 and y >= y1 and x < x2 and y < y2 and z >= minZ and z <= maxZ
end

local function isIndoorBuildingSquare(def, square)
    if not square or not defContainsSquare(def, square) then return false end
    local room = safeCall(function() return square:getRoom() end, nil)
    if not room then return false end
    if safeCall(function() return square:isOutside() end, false) then return false end
    return true
end

local function isSpawnableSquare(square)
    if not square then return false end
    if not safeCall(function() return square:isSolidFloor() end, true) then return false end
    if not safeCall(function() return square:isFree(true) end, false) then return false end
    if safeCall(function() return square:isVehicleIntersecting() end, false) then return false end
    return true
end

local function isVisibleToPlayer(square, player)
    if not square or not player then return false end
    local playerNum = safeCall(function() return player:getPlayerNum() end, 0) or 0
    return safeCall(function() return square:isCanSee(playerNum) end, false) or false
end

local function isVisibleToAnyPlayer(square)
    local players = allPlayers()
    for _, player in ipairs(players) do
        if isVisibleToPlayer(square, player) then
            return true
        end
    end
    return false
end

local function isNearAnyPlayer(square, minDistance)
    if minDistance <= 0 then return false end

    local sx = square:getX() + 0.5
    local sy = square:getY() + 0.5
    local players = allPlayers()
    for _, player in ipairs(players) do
        if distance2d(sx, sy, player:getX(), player:getY()) < minDistance then
            return true
        end
    end

    return false
end

local function passesSafetyFilters(square, player, opts)
    if opts.excludePlayerFloor and math.floor(square:getZ()) == math.floor(player:getZ()) then
        return false, "playerFloor"
    end

    if isNearAnyPlayer(square, opts.minPlayerDistance) then
        return false, "nearPlayer"
    end

    if opts.avoidVisible and isVisibleToAnyPlayer(square) then
        return false, "visible"
    end

    if opts.avoidOnScreen and safeCall(function() return square:IsOnScreen() end, false) then
        return false, "onScreen"
    end

    return true, nil
end

local function addSquare(result, seen, square, source)
    if not square then return false end
    local key = squareKey(square)
    if seen[key] then return false end

    seen[key] = true
    result.all[#result.all + 1] = square
    result.sources[source] = (result.sources[source] or 0) + 1
    addFloorCount(result, square:getZ(), "indoor")
    return true
end

local function collectSquaresFromRooms(def, result, seen)
    local rooms = safeCall(function() return def:getRooms() end, nil)
    for i = 0, listSize(rooms) - 1 do
        local roomDef = listGet(rooms, i)
        local isoRoom = safeCall(function() return roomDef:getIsoRoom() end, nil)
        local squares = isoRoom and safeCall(function() return isoRoom:getSquares() end, nil) or nil
        for j = 0, listSize(squares) - 1 do
            local square = listGet(squares, j)
            if isIndoorBuildingSquare(def, square) then
                addSquare(result, seen, square, "room")
            end
        end
    end
end

local function collectSquaresFromBounds(def, result, seen)
    local cell = getCell()
    if not cell then return end

    local x1 = safeCall(function() return def:getX() end, 0) or 0
    local y1 = safeCall(function() return def:getY() end, 0) or 0
    local x2 = safeCall(function() return def:getX2() end, x1) or x1
    local y2 = safeCall(function() return def:getY2() end, y1) or y1
    local z1 = safeCall(function() return def:getMinLevel() end, 0) or 0
    local z2 = safeCall(function() return def:getMaxLevel() end, z1) or z1

    for z = z1, z2 do
        for x = x1, x2 - 1 do
            for y = y1, y2 - 1 do
                local square = cell:getGridSquare(x, y, z)
                if isIndoorBuildingSquare(def, square) then
                    addSquare(result, seen, square, "bounds")
                end
            end
        end
    end
end

local function collectBuildingSquares(def)
    local result = {
        all = {},
        candidates = {},
        floors = {},
        sources = {},
        rejected = {
            blocked = 0,
            playerFloor = 0,
            nearPlayer = 0,
            visible = 0,
            onScreen = 0,
        },
    }
    local seen = {}

    collectSquaresFromRooms(def, result, seen)
    collectSquaresFromBounds(def, result, seen)

    return result
end

local function countExistingBuildingZombies(def, stats)
    local count = 0
    local cell = getCell()
    local zombieList = cell and cell:getZombieList() or nil

    for i = 0, listSize(zombieList) - 1 do
        local zombie = listGet(zombieList, i)
        local alive = zombie and not safeCall(function() return zombie:isDead() end, false)
        local square = alive and safeCall(function() return zombie:getSquare() end, nil) or nil
        if square and isIndoorBuildingSquare(def, square) then
            count = count + 1
            addFloorCount(stats, square:getZ(), "existing")
        end
    end

    return count
end

local function sandboxNumber(path, fallback)
    if SandboxVars and SandboxVars.ZombieConfig and SandboxVars.ZombieConfig[path] ~= nil then
        return tonumber(SandboxVars.ZombieConfig[path]) or fallback
    end

    local option = getSandboxOptions and getSandboxOptions():getOptionByName("ZombieConfig." .. path) or nil
    if option then
        return tonumber(option:getValue()) or fallback
    end

    return fallback
end

local function effectivePopulation()
    local popMultiplier = sandboxNumber("PopulationMultiplier", 1.0)
    local startMultiplier = sandboxNumber("PopulationStartMultiplier", 1.0)
    local peakMultiplier = sandboxNumber("PopulationPeakMultiplier", 1.0)
    local peakDay = math.max(1, sandboxNumber("PopulationPeakDay", 1.0))
    local worldHours = getGameTime and getGameTime():getWorldAgeHours() or 0
    local day = worldHours / 24
    local t = math.max(0, math.min(1, day / peakDay))
    local curve = startMultiplier + ((peakMultiplier - startMultiplier) * t)

    return {
        value = popMultiplier * curve,
        populationMultiplier = popMultiplier,
        populationStartMultiplier = startMultiplier,
        populationPeakMultiplier = peakMultiplier,
        populationPeakDay = peakDay,
        worldAgeHours = worldHours,
        curve = curve,
    }
end

local function calculateTarget(spawnableSquares, currentZombies, opts)
    local pop = effectivePopulation()
    local raw = math.floor(((spawnableSquares / opts.densityDivisor) * pop.value * opts.densityScale) + 0.5)
    local target = opts.target or raw
    target = math.min(opts.cap, math.max(0, target))

    local needed = target - currentZombies
    if needed < 0 then needed = 0 end
    if currentZombies + needed > opts.cap then
        needed = math.max(0, opts.cap - currentZombies)
    end

    return target, needed, raw, pop
end

local function buildAnalysisForDef(def, player, merged, source)
    local stats = collectBuildingSquares(def)
    local spawnableSquares = 0

    for _, square in ipairs(stats.all) do
        if isSpawnableSquare(square) then
            spawnableSquares = spawnableSquares + 1
            addFloorCount(stats, square:getZ(), "spawnable")

            local ok, reason = passesSafetyFilters(square, player, merged)
            if ok then
                stats.candidates[#stats.candidates + 1] = square
                addFloorCount(stats, square:getZ(), "safe")
            elseif reason and stats.rejected[reason] ~= nil then
                stats.rejected[reason] = stats.rejected[reason] + 1
            end
        else
            stats.rejected.blocked = stats.rejected.blocked + 1
        end
    end

    local existingZombies = countExistingBuildingZombies(def, stats)
    local target, needed, rawTarget, pop = calculateTarget(spawnableSquares, existingZombies, merged)
    local planned = math.min(needed, #stats.candidates)

    local x1 = safeCall(function() return def:getX() end, 0) or 0
    local y1 = safeCall(function() return def:getY() end, 0) or 0
    local x2 = (safeCall(function() return def:getX2() end, x1) or x1) - 1
    local y2 = (safeCall(function() return def:getY2() end, y1) or y1) - 1
    local z1 = safeCall(function() return def:getMinLevel() end, 0) or 0
    local z2 = safeCall(function() return def:getMaxLevel() end, z1) or z1

    return {
        kind = "building",
        player = player,
        def = def,
        opts = merged,
        bounds = { x1 = x1, y1 = y1, x2 = x2, y2 = y2, z1 = z1, z2 = z2 },
        floors = stats.floors,
        sources = stats.sources,
        rejected = stats.rejected,
        indoorSquares = #stats.all,
        spawnableSquares = spawnableSquares,
        safeSquares = #stats.candidates,
        currentZombies = existingZombies,
        rawTarget = rawTarget,
        target = target,
        needed = needed,
        planned = planned,
        pop = pop,
        candidates = stats.candidates,
        source = source,
    }, nil
end

local function buildAnalysis(capOverride, opts, playerIndex)
    local merged = mergeOptions(capOverride, opts)
    local player = playerAt(playerIndex)
    if not player then
        return nil, "No player found."
    end

    local def = getBuildingDefFromPlayer(player)
    if not def then
        return nil, "Stand inside a detected building first. PZ returned no current building metadata."
    end

    return buildAnalysisForDef(def, player, merged, { mode = "here" })
end

local function parseAtArgs(x, y, z, capOverride, opts, playerIndex)
    local parsedX = tonumber(x)
    local parsedY = tonumber(y)
    if not parsedX or not parsedY then
        return nil, "x and y coordinates are required numbers."
    end

    if type(z) == "table" then
        playerIndex = opts
        opts = z
        capOverride = nil
        z = nil
    elseif type(capOverride) == "table" and opts == nil then
        opts = capOverride
        capOverride = nil
    end

    local parsedZ = nil
    if z ~= nil then
        parsedZ = tonumber(z)
        if not parsedZ then
            return nil, "z coordinate must be a number when provided."
        end
    end

    return {
        x = math.floor(parsedX),
        y = math.floor(parsedY),
        z = parsedZ and math.floor(parsedZ) or nil,
        capOverride = capOverride,
        opts = opts,
        playerIndex = playerIndex,
    }, nil
end

local function buildAnalysisAt(x, y, z, capOverride, opts, playerIndex)
    local args, err = parseAtArgs(x, y, z, capOverride, opts, playerIndex)
    if not args then return nil, err end

    local player = playerAt(args.playerIndex)
    if not player then
        return nil, "No player found."
    end

    local targetZ = args.z
    if targetZ == nil then
        targetZ = math.floor(player:getZ())
    end

    local cell = getCell()
    local square = cell and cell:getGridSquare(args.x, args.y, targetZ) or nil
    if not square then
        return nil, "No loaded square found at " .. tostring(args.x) .. "," .. tostring(args.y) .. "," .. tostring(targetZ) .. "."
    end

    local def = getBuildingDefFromSquare(square)
    if not def then
        return nil, "No building detected at " .. tostring(args.x) .. "," .. tostring(args.y) .. "," .. tostring(targetZ) .. "."
    end

    local merged = mergeOptions(args.capOverride, args.opts)
    return buildAnalysisForDef(def, player, merged, { mode = "at", x = args.x, y = args.y, z = targetZ })
end

local function shuffle(list)
    for i = #list, 2, -1 do
        local j = 1
        if ZombRand then
            j = ZombRand(i) + 1
        else
            j = math.random(i)
        end
        list[i], list[j] = list[j], list[i]
    end
end

local function prepareQueueCandidates(analysis)
    local candidates = {}
    for i = 1, #analysis.candidates do
        candidates[i] = analysis.candidates[i]
    end

    shuffle(candidates)

    while #candidates > analysis.planned do
        table.remove(candidates)
    end

    for _, square in ipairs(candidates) do
        addFloorCount(analysis, square:getZ(), "queued")
    end

    return candidates
end

local function formatNumber(value)
    return tostring(math.floor((tonumber(value) or 0) * 100 + 0.5) / 100)
end

local function floorSummary(floors)
    local keys = {}
    for key in pairs(floors) do
        keys[#keys + 1] = key
    end
    table.sort(keys, function(a, b) return tonumber(a) < tonumber(b) end)

    local parts = {}
    for _, key in ipairs(keys) do
        local item = floors[key]
        parts[#parts + 1] = "z" .. key
            .. " spawnable=" .. tostring(item.spawnable)
            .. " safe=" .. tostring(item.safe)
            .. " existing=" .. tostring(item.existing)
            .. " queued=" .. tostring(item.queued)
    end

    return table.concat(parts, " | ")
end

local function printAnalysis(prefix, analysis)
    local bounds = analysis.bounds
    if analysis.source and analysis.source.mode == "at" then
        log(prefix .. " target square x=" .. tostring(analysis.source.x)
            .. " y=" .. tostring(analysis.source.y)
            .. " z=" .. tostring(analysis.source.z))
    end
    log(prefix .. " building bounds x=" .. tostring(bounds.x1) .. "-" .. tostring(bounds.x2)
        .. " y=" .. tostring(bounds.y1) .. "-" .. tostring(bounds.y2)
        .. " z=" .. tostring(bounds.z1) .. "-" .. tostring(bounds.z2))
    log("indoor=" .. tostring(analysis.indoorSquares)
        .. ", spawnable=" .. tostring(analysis.spawnableSquares)
        .. ", safe=" .. tostring(analysis.safeSquares)
        .. ", currentZombies=" .. tostring(analysis.currentZombies))
    log("population effective=" .. formatNumber(analysis.pop.value)
        .. " curve=" .. formatNumber(analysis.pop.curve)
        .. " worldHours=" .. formatNumber(analysis.pop.worldAgeHours))
    log("rawTarget=" .. tostring(analysis.rawTarget)
        .. ", target=" .. tostring(analysis.target)
        .. ", cap=" .. tostring(analysis.opts.cap)
        .. ", wouldSpawn=" .. tostring(analysis.planned))
    log("rejected blocked=" .. tostring(analysis.rejected.blocked)
        .. ", playerFloor=" .. tostring(analysis.rejected.playerFloor)
        .. ", nearPlayer=" .. tostring(analysis.rejected.nearPlayer)
        .. ", visible=" .. tostring(analysis.rejected.visible)
        .. ", onScreen=" .. tostring(analysis.rejected.onScreen))
    log("floors: " .. floorSummary(analysis.floors))
end

local function queueHookRemove()
    if tickHooked and Events and Events.OnTick then
        Events.OnTick.Remove(CJSZombieRestore.onTick)
    end
    tickHooked = false
end

local function queueHookAdd()
    if not tickHooked and Events and Events.OnTick then
        Events.OnTick.Add(CJSZombieRestore.onTick)
        tickHooked = true
    end
end

local function spawnOne(square, opts)
    if not square or not isSpawnableSquare(square) then
        return false, "square no longer spawnable"
    end

    local x = square:getX() + 0.25 + ((ZombRand and ZombRand(50) or math.random(0, 49)) / 100)
    local y = square:getY() + 0.25 + ((ZombRand and ZombRand(50) or math.random(0, 49)) / 100)
    local z = square:getZ()
    local zombie = createZombie(x, y, z, nil, 0, IsoDirections.S)
    if not zombie then
        return false, "createZombie returned nil"
    end

    local data = zombie:getModData()
    data.cjsZombieRestore = true
    data.cjsZombieRestoreVersion = CJSZombieRestore.version
    data.cjsZombieRestoreSpawnedAt = getGameTime and getGameTime():getWorldAgeHours() or 0

    safeCall(function() zombie:setTarget(nil) end, nil)

    if opts.sittingChance > 0 and ZombRand and ZombRand(100) < opts.sittingChance then
        safeCall(function() zombie:setSitAgainstWall(true) end, nil)
    end

    return true, zombie
end

function CJSZombieRestore.onTick()
    if not activeQueue then
        queueHookRemove()
        return
    end

    tickCounter = tickCounter + 1
    if tickCounter < activeQueue.opts.ticksBetweenBatches then return end
    tickCounter = 0

    local spawnedThisBatch = 0
    while spawnedThisBatch < activeQueue.opts.spawnPerBatch and activeQueue.index <= #activeQueue.squares do
        local square = activeQueue.squares[activeQueue.index]
        activeQueue.index = activeQueue.index + 1

        local ok, reason = spawnOne(square, activeQueue.opts)
        if ok then
            activeQueue.spawned = activeQueue.spawned + 1
            spawnedThisBatch = spawnedThisBatch + 1
        else
            activeQueue.failed = activeQueue.failed + 1
            activeQueue.lastFailure = reason
        end
    end

    if activeQueue.index > #activeQueue.squares then
        log("spawn complete: spawned=" .. tostring(activeQueue.spawned)
            .. ", failed=" .. tostring(activeQueue.failed)
            .. ", requested=" .. tostring(activeQueue.requested))
        activeQueue = nil
        queueHookRemove()
    end
end

function CJSZombieRestore.previewHere(capOverride, opts, playerIndex)
    local analysis, err = buildAnalysis(capOverride, opts, playerIndex)
    if not analysis then
        log("preview failed: " .. tostring(err))
        return nil
    end

    printAnalysis("preview", analysis)
    CJSZombieRestore.lastPreview = analysis
    return analysis
end

function CJSZombieRestore.previewAt(x, y, z, capOverride, opts, playerIndex)
    local analysis, err = buildAnalysisAt(x, y, z, capOverride, opts, playerIndex)
    if not analysis then
        log("previewAt failed: " .. tostring(err))
        return nil
    end

    printAnalysis("previewAt", analysis)
    CJSZombieRestore.lastPreview = analysis
    return analysis
end

local function startSpawn(analysis)
    if analysis.planned <= 0 then
        printAnalysis("spawn", analysis)
        log("nothing to spawn.")
        CJSZombieRestore.lastPreview = analysis
        return analysis
    end

    local squares = prepareQueueCandidates(analysis)
    printAnalysis("spawn", analysis)

    activeQueue = {
        opts = analysis.opts,
        squares = squares,
        index = 1,
        requested = #squares,
        spawned = 0,
        failed = 0,
        lastFailure = nil,
    }
    tickCounter = 0
    CJSZombieRestore.lastPreview = analysis

    log("queued spawn: requested=" .. tostring(#squares)
        .. ", batch=" .. tostring(analysis.opts.spawnPerBatch)
        .. ", ticksBetweenBatches=" .. tostring(analysis.opts.ticksBetweenBatches))
    queueHookAdd()

    return analysis
end

function CJSZombieRestore.spawnHere(capOverride, opts, playerIndex)
    if activeQueue then
        log("spawn already running. Use CJSZombieRestore.stop() first if you want to cancel it.")
        return nil
    end

    local analysis, err = buildAnalysis(capOverride, opts, playerIndex)
    if not analysis then
        log("spawn failed: " .. tostring(err))
        return nil
    end

    return startSpawn(analysis)
end

function CJSZombieRestore.spawnAt(x, y, z, capOverride, opts, playerIndex)
    if activeQueue then
        log("spawn already running. Use CJSZombieRestore.stop() first if you want to cancel it.")
        return nil
    end

    local analysis, err = buildAnalysisAt(x, y, z, capOverride, opts, playerIndex)
    if not analysis then
        log("spawnAt failed: " .. tostring(err))
        return nil
    end

    return startSpawn(analysis)
end

function CJSZombieRestore.status()
    if not activeQueue then
        log("status: idle")
        return nil
    end

    local remaining = math.max(0, #activeQueue.squares - activeQueue.index + 1)
    log("status: spawned=" .. tostring(activeQueue.spawned)
        .. ", failed=" .. tostring(activeQueue.failed)
        .. ", remaining=" .. tostring(remaining)
        .. ", requested=" .. tostring(activeQueue.requested))
    return activeQueue
end

function CJSZombieRestore.stop()
    if not activeQueue then
        log("stop: no active spawn queue")
        queueHookRemove()
        return false
    end

    log("stop: cancelled after spawned=" .. tostring(activeQueue.spawned)
        .. ", failed=" .. tostring(activeQueue.failed))
    activeQueue = nil
    queueHookRemove()
    return true
end

function CJSZombieRestore.help()
    log("commands:")
    log("  CJSZombieRestore.previewHere()")
    log("  CJSZombieRestore.previewAt(5148, 15408)")
    log("  CJSZombieRestore.previewAt(5148, 15408, 0)")
    log("  CJSZombieRestore.spawnHere()")
    log("  CJSZombieRestore.spawnHere(200)")
    log("  CJSZombieRestore.spawnAt(5148, 15408)")
    log("  CJSZombieRestore.spawnAt(5148, 15408, 0, 200)")
    log("  CJSZombieRestore.spawnHere(200, { includePlayerFloor = true })")
    log("  CJSZombieRestore.spawnHere(200, { avoidOnScreen = true })")
    log("  CJSZombieRestore.status()")
    log("  CJSZombieRestore.stop()")
end

log("loaded " .. CJSZombieRestore.version .. ". Run CJSZombieRestore.help() for commands.")
