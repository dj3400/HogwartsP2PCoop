-- HLSplitProbe v1: Phase 1 discovery probe for Hogwarts Legacy split screen.
--
-- What it does: on Ctrl+Alt+Y it runs one timed sequence
--   snapshot -> CreatePlayer -> snapshots -> RemovePlayer -> snapshots
-- and writes everything it sees to UE4SS.log with the prefix [HLProbe].
-- Ctrl+Alt+U writes one snapshot and changes nothing.
--
-- Mutations: exactly the two engine calls the stock UE4SS SplitScreenMod makes
-- (GameplayStatics:CreatePlayer and :RemovePlayer). Owner: this probe.
-- Precondition: exactly one local player controller with a pawn.
-- Rollback: the sequence removes the player it created; the trial then ends the
-- game process and restores the saves.
-- Unlike the stock mod it never touches bOffsetPlayerGamepadIds.
--
-- Everything else is a read. Names taken from community headers
-- (Biped_Player, GetTheBipedPlayer, m_pPhoenixHUD) are looked up first and
-- reported as "not found" when this build does not have them.

local UEHelpers = require("UEHelpers")

local TAG = "[HLProbe] "
local CREATE_HOLD_MS = 100000

local function log(s)
    print(TAG .. tostring(s) .. "\n")
end

-- A player's copy has no test keys and no live console: the file dev.txt in the mod's folder brings them back. On a build of
-- the game this mod was not made for, a player's copy does nothing at all but say so.
-- (HL_DEV is global on purpose: this script is close to Lua's limit of local names)
HL_DEV = false
-- v101: the mod writes in the game's language. hl_texts.lua has the words; what it does not have is said in English.
HL_TEXTS = { now = "enUS" }
pcall(function() local t = require("hl_texts") HL_TEXTS.langs, HL_TEXTS.words, HL_TEXTS.marks, HL_TEXTS.alphabets = t.langs, t.words, t.marks, t.alphabets end)
function HL_TR(s)
    local w, i = HL_TEXTS.words and HL_TEXTS.words[s], HL_TEXTS.langs and HL_TEXTS.langs[HL_TEXTS.now]
    return w and i and w[i] or s
end
function HL_LANG()      -- asks the game which language it is in (it says pt-BR, its files and hl_texts.lua ptBR); true when it changed
    local was, l = HL_TEXTS.now, HL_TEXTS.force
    if not l then
        pcall(function()
            l = StaticFindObject("/Script/Phoenix.Default__UIBlueprintFunctionLibrary"):GetCurrentLanguage()
            if type(l) ~= "string" then l = l:ToString() end
        end)
    end
    l = type(l) == "string" and l:gsub("%A", "") or ""
    local at = #l > 1 and "enUS" or was
    for _, k in ipairs(HL_TEXTS.langs or {}) do
        if k == l then at = k break end
        if at == "enUS" and k:sub(1, 2) == l:sub(1, 2):lower() then at = k end
    end
    HL_TEXTS.now = at
    return at ~= was
end
HL_EVENTS = false      -- v97: the event log, the monitor and the counts after a join run in a test only: the word "events" in dev.txt, or HL.mark()
do
    local dev = io.open("ue4ss/Mods/HLSplitProbe/dev.txt", "r")
    if dev then HL_DEV, HL_EVENTS = true, (dev:read("a") or ""):find("events", 1, true) ~= nil dev:close() end
    HL_ORIG_REGISTER_KEYBIND = RegisterKeyBind
    if not HL_DEV then RegisterKeyBind = function() end
    else      -- v96: Ctrl dodges in this game, so a letter right after it is play, not a test key: letters want Alt too (Ctrl+Alt+G)
        local bind = RegisterKeyBind
        RegisterKeyBind = function(key, with, f)
            if type(key) == "number" and key >= Key.A and key <= Key.Z then with = { ModifierKey.CONTROL, ModifierKey.ALT } end
            return bind(key, with, f)
        end
    end
    local dll = "ue4ss\\Mods\\HLSplitProbe\\native\\hlnative.dll"
    local known = package.loadlib(dll, "hl_build_known")
    if not known or select("#", known()) ~= 1 then   -- (it answers with the number of values it returns)
        log("this build of the game is not known to the mod" .. (known and "" or ", or its hlnative.dll could not be loaded"))
        if not HL_DEV then
            local tell = package.loadlib(dll, "hl_build_tell")
            pcall(function()      -- (in every language: nothing of a game it does not know is asked, so the module goes by Windows)
                local f = io.open("ue4ss/Mods/HLSplitProbe/native_in.txt", "w")
                for _, l in ipairs({ "enUS", table.unpack(HL_TEXTS.langs or {}) }) do
                    HL_TEXTS.now = l
                    f:write(l, "\tHogwarts Legacy: ", HL_TR("Split screen"), "\t", HL_TR("The split screen mod is off.||It was made for another version of Hogwarts Legacy than the one installed here (the game was probably updated). The game itself works as usual; the split screen needs a newer version of the mod."), "\n")
                end
                f:close()
            end)
            if tell then tell() end
            log("the split screen stays off")
            return
        end
    end
end

-- the native side's log starts anew once it is large
do
    local p = "ue4ss/Mods/HLSplitProbe/native_out"
    local f = io.open(p .. ".txt", "rb")
    local n = f and f:seek("end") or 0
    if f then f:close() end
    if n > 2000000 then os.remove(p .. ".old.txt") os.rename(p .. ".txt", p .. ".old.txt") end
end
local function valid(o)
    if o == nil then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

-- v97: a class or function of the game's own files, when a thing of that class is there. Asked for by its path, one that is not
-- loaded makes the engine search through everything: 20 ms each time, a hitch when it is done again and again.
function HL_LOADED(path)
    if not valid(FindFirstOf(path:match("%.([%w_]+)"))) then return nil end
    return StaticFindObject(path)
end

local function name(o)
    if not valid(o) then return "<none>" end
    local ok, r = pcall(function() return o:GetFullName() end)
    if ok and r then return r end
    return "<name error>"
end

local function get(o, prop)
    if not valid(o) then return nil end
    local ok, r = pcall(function() return o[prop] end)
    if ok then return r end
    return nil
end

local function call(o, fn, ...)
    if not valid(o) then return nil end
    local args = { ... }
    local ok, r = pcall(function() return o[fn](o, table.unpack(args)) end)
    if ok then return r end
    return nil
end

local function vec3(v)
    if v == nil then return "<nil>" end
    local ok, s = pcall(function() return string.format("(%.1f, %.1f, %.1f)", v.X, v.Y, v.Z) end)
    if ok then return s end
    return "<vec3 error>"
end

local function vec2(v)
    if v == nil then return "<nil>" end
    local ok, s = pcall(function() return string.format("(%.3f, %.3f)", v.X, v.Y) end)
    if ok then return s end
    return "<vec2 error>"
end

local function rot(v)
    if v == nil then return "<nil>" end
    local ok, s = pcall(function() return string.format("(P %.1f, Y %.1f, R %.1f)", v.Pitch, v.Yaw, v.Roll) end)
    if ok then return s end
    return "<rot error>"
end

local function count(arr)
    if arr == nil then return "<nil>" end
    local ok, n = pcall(function() return #arr end)
    if ok then return tostring(n) end
    return "<count error>"
end

local function chain(o)
    if not valid(o) then return "<none>" end
    local parts = {}
    pcall(function()
        local c = o:GetClass()
        local n = 0
        while valid(c) and n < 14 do
            parts[#parts + 1] = c:GetFName():ToString()
            c = c:GetSuperStruct()
            n = n + 1
        end
    end)
    return table.concat(parts, " < ")
end

local function all(className)
    local out = {}
    local ok, found = pcall(function() return FindAllOf(className) end)
    if ok and found then
        for _, o in pairs(found) do
            if valid(o) then out[#out + 1] = o end
        end
    end
    return out
end

local function dumpPawn(prefix, pawn, withChain)
    if not valid(pawn) then
        log(prefix .. "pawn <none>")
        return
    end
    local move = get(pawn, "CharacterMovement")
    log(prefix .. "pawn " .. name(pawn))
    log(prefix .. "  location " .. vec3(call(pawn, "K2_GetActorLocation"))
        .. " velocity " .. vec3(call(pawn, "GetVelocity"))
        .. " movementMode " .. tostring(get(move, "MovementMode"))
        .. " hidden " .. tostring(get(pawn, "bHidden")))
    log(prefix .. "  controller " .. name(get(pawn, "Controller")))
    if withChain then log(prefix .. "  class chain: " .. chain(pawn)) end
end

local function dumpController(index, pc, withChain)
    local prefix = "  pc[" .. index .. "] "
    log(prefix .. name(pc))
    local lp = get(pc, "Player")
    local controllerId = "<unknown>"
    pcall(function() controllerId = tostring(lp.ControllerId) end)
    log(prefix .. "  player " .. name(lp) .. " controllerId " .. controllerId
        .. " isLocal " .. tostring(call(pc, "IsLocalController")))
    dumpPawn(prefix .. "  ", get(pc, "Pawn"), withChain)
    log(prefix .. "  acknowledgedPawn " .. name(get(pc, "AcknowledgedPawn")))
    log(prefix .. "  controlRotation " .. rot(call(pc, "GetControlRotation")))
    local pcm = get(pc, "PlayerCameraManager")
    log(prefix .. "  cameraManager " .. name(pcm))
    log(prefix .. "  viewTarget " .. name(call(pc, "GetViewTarget"))
        .. " cameraLocation " .. vec3(call(pcm, "GetCameraLocation")))
    log(prefix .. "  MyHUD " .. name(get(pc, "MyHUD")))
    log(prefix .. "  m_pPhoenixHUD " .. name(get(pc, "m_pPhoenixHUD")))
    if withChain then
        log(prefix .. "  controller class chain: " .. chain(pc))
        log(prefix .. "  cameraManager class chain: " .. chain(pcm))
        log(prefix .. "  MyHUD class chain: " .. chain(get(pc, "MyHUD")))
    end
end

-- v17 view probe: what decides the visible half and the black half.
local membersDone = false
local function members(path)
    local cls = nil
    pcall(function() cls = StaticFindObject(path) end)
    if not valid(cls) then log("  members " .. path .. ": not found") return end
    local props, fns = {}, {}
    pcall(function() cls:ForEachProperty(function(p) props[#props + 1] = tostring(p:GetFName():ToString()) end) end)
    pcall(function() cls:ForEachFunction(function(f) fns[#fns + 1] = tostring(f:GetFName():ToString()) end) end)
    log("  members " .. path .. " chain " .. chain(cls))
    log("    props(" .. #props .. "): " .. table.concat(props, ", "))
    log("    fns(" .. #fns .. "): " .. table.concat(fns, ", "))
end

local function viewDump()
    log("--- view")
    if not membersDone then
        membersDone = true
        for _, p in ipairs({
            "/Script/Phoenix.PhoenixGameViewportClient",
            "/Script/CameraStack.CameraStackPrimaryCameraTargetGetter",
            "/Script/CameraStack.CameraStackManager",
            "/Script/Phoenix.PhoenixCameraStackManager",
            "/Script/Phoenix.BTT_Camera_SetPrimaryTargetActor",
            "/Script/CameraStack.BTT_Camera_SetPrimaryTargetActor",
        }) do pcall(members, p) end
    end
    for _, cls in ipairs({ "CameraStackPrimaryCameraTargetGetter", "PlayerCameraManager", "CameraStackActor" }) do
        local found = all(cls)
        log("  instances " .. cls .. " " .. #found)
        for i, o in ipairs(found) do
            if i > 8 then break end
            log("    [" .. i .. "] " .. name(o) .. " owner " .. name(get(o, "Owner")) .. " pcOwner " .. name(get(o, "PCOwner")))
        end
    end
    for i, pc in ipairs(all("PlayerController")) do
        local cm = get(pc, "PlayerCameraManager")
        local vtTarget = nil
        pcall(function() vtTarget = cm.ViewTarget.Target end)
        log("  pc[" .. i .. "] " .. name(pc) .. " camMgr " .. name(cm)
            .. " viewTarget " .. name(vtTarget) .. " GetViewTarget " .. name(call(pc, "GetViewTarget"))
            .. " camLoc " .. vec3(call(cm, "GetCameraLocation")) .. " camRot " .. rot(call(cm, "GetCameraRotation")))
    end
    log("--- end view")
end

local function snapshot(label, withChain)
    log("=== SNAPSHOT " .. label .. " clock=" .. string.format("%.3f", os.clock()))

    local gms = UEHelpers.GetGameMapsSettings()
    log("settings bUseSplitscreen=" .. tostring(get(gms, "bUseSplitscreen"))
        .. " bOffsetPlayerGamepadIds=" .. tostring(get(gms, "bOffsetPlayerGamepadIds"))
        .. " TwoPlayerSplitscreenLayout=" .. tostring(get(gms, "TwoPlayerSplitscreenLayout")))

    local vp = UEHelpers.GetGameViewportClient()
    log("viewportClient " .. name(vp)
        .. " MaxSplitscreenPlayers=" .. tostring(get(vp, "MaxSplitscreenPlayers"))
        .. " ActiveSplitscreenType=" .. tostring(get(vp, "ActiveSplitscreenType"))
        .. " bDisableSplitScreenOverride=" .. tostring(get(vp, "bDisableSplitScreenOverride")))

    local world = UEHelpers.GetWorld()
    log("world " .. name(world)
        .. " levels=" .. count(get(world, "Levels"))
        .. " streamingLevels=" .. count(get(world, "StreamingLevels")))

    if withChain then
        log("viewportClient class chain: " .. chain(vp))
        log("gameInstance " .. name(UEHelpers.GetGameInstance()) .. " class chain: " .. chain(UEHelpers.GetGameInstance()))
        log("gameMode " .. name(UEHelpers.GetGameModeBase()) .. " class chain: " .. chain(UEHelpers.GetGameModeBase()))
    end

    local lps = all("LocalPlayer")
    log("localPlayers " .. #lps)
    for i, lp in ipairs(lps) do
        local controllerId = "<unknown>"
        pcall(function() controllerId = tostring(lp.ControllerId) end)
        log("  lp[" .. i .. "] " .. name(lp) .. " controllerId " .. controllerId
            .. " origin " .. vec2(get(lp, "Origin")) .. " size " .. vec2(get(lp, "Size")))
        log("  lp[" .. i .. "]   playerController " .. name(get(lp, "PlayerController")))
    end

    local pcs = all("PlayerController")
    log("playerControllers " .. #pcs)
    for i, pc in ipairs(pcs) do dumpController(i, pc, withChain) end

    local bipeds = all("Biped_Player")
    log("Biped_Player instances " .. #bipeds .. (#bipeds == 0 and " (class not found or no instances)" or ""))
    for i, b in ipairs(bipeds) do dumpPawn("  biped[" .. i .. "] ", b, false) end

    local huds = all("HUD")
    log("HUD actors " .. #huds)
    for i, h in ipairs(huds) do
        log("  hud[" .. i .. "] " .. name(h) .. " owner " .. name(get(h, "PlayerOwner")))
    end

    local fn = nil
    pcall(function() fn = StaticFindObject("/Script/Phoenix.Biped_Player:GetTheBipedPlayer") end)
    if valid(fn) then
        local cdo = nil
        pcall(function() cdo = StaticFindObject("/Script/Phoenix.Default__Biped_Player") end)
        local ok, r = pcall(function() return cdo:GetTheBipedPlayer() end)
        if ok then
            log("GetTheBipedPlayer() -> " .. name(r))
        else
            log("GetTheBipedPlayer() call failed: " .. tostring(r))
        end
    else
        log("GetTheBipedPlayer: function not found on this build")
    end

    pcall(viewDump)
    log("=== END " .. label)
end

local function localControllers()
    local out = {}
    for _, pc in ipairs(all("PlayerController")) do
        if valid(get(pc, "Player")) then out[#out + 1] = pc end
    end
    return out
end

local function onGameThread(fn)
    ExecuteInGameThread(function()
        local ok, err = pcall(fn)
        if not ok then log("ERROR " .. tostring(err)) end
    end)
end

-- v34: delays run on the game thread (ExecuteInGameThreadWithDelay, present in this UE4SS
-- build), so no probe Lua runs on UE4SS's async thread. Probe 35 crashed in UE4SS's Lua
-- dispatch on a corrupt table while the async-thread route ran ten times a second.
local GT_DELAY = type(ExecuteInGameThreadWithDelay) == "function"
local function after(ms, fn)
    if GT_DELAY then
        ExecuteInGameThreadWithDelay(math.floor(ms), function()
            local ok, err = pcall(fn)
            if not ok then log("ERROR " .. tostring(err)) end
        end)
    else
        ExecuteWithDelay(ms, function() onGameThread(fn) end)
    end
end

local running = false
local created = nil

local herThings = {}      -- what has to go with her; filled in further down
local function removeCreated()
    if not valid(created) then
        log("remove: the created controller is no longer valid; nothing removed")
        return
    end
    local locals = localControllers()
    if #locals < 2 then
        log("remove: fewer than two local controllers; nothing removed")
        return
    end
    if herThings.before then local ok, e = pcall(herThings.before) if not ok then log("remove: ERROR " .. tostring(e)) end end
    log("remove: RemovePlayer " .. name(created))
    UEHelpers.GetGameplayStatics():RemovePlayer(created, true)
    created = nil
    if herThings.after then local ok, e = pcall(herThings.after) if not ok then log("remove: ERROR " .. tostring(e)) end end
end

local function runSequence()
    if running then
        log("sequence already running; ignored")
        return
    end
    running = true
    onGameThread(function()
        snapshot("before-create", true)

        -- v3: list the reflected functions of the player classes (read-only),
        -- to look for whatever sets "the player".
        for _, path in ipairs({
            "/Script/Phoenix.Biped_Player",
            "/Script/Phoenix.Biped_PlayerController",
            "/Script/Phoenix.PhoenixPlayerController",
            "/Script/Phoenix.PhoenixGameInstance",
            "/Script/Phoenix.PhoenixGameMode",
        }) do
            local names = {}
            local ok, err = pcall(function()
                local cls = StaticFindObject(path)
                if not valid(cls) then error("class not found") end
                cls:ForEachFunction(function(fn)
                    names[#names + 1] = fn:GetFName():ToString()
                end)
            end)
            if ok then
                table.sort(names)
                log("functions " .. path .. " (" .. #names .. "): " .. table.concat(names, ", "))
            else
                log("functions " .. path .. ": " .. tostring(err))
            end
        end

        -- v4: reflected members of the game's input class, and every class of the
        -- GameLogic and ControlMapper modules with its functions (read-only, once).
        pcall(function()
            local cls = StaticFindObject("/Script/Phoenix.PhoenixPlayerInput")
            if not valid(cls) then log("PhoenixPlayerInput: class not found") return end
            local props = {}
            cls:ForEachProperty(function(p) props[#props + 1] = p:GetFName():ToString() end)
            log("PhoenixPlayerInput chain: " .. (function()
                local parts, c, n = {}, cls, 0
                while valid(c) and n < 8 do parts[#parts + 1] = c:GetFName():ToString(); c = c:GetSuperStruct(); n = n + 1 end
                return table.concat(parts, " < ")
            end)())
            log("PhoenixPlayerInput properties (" .. #props .. "): " .. table.concat(props, ", "))
        end)
        pcall(function()
            local n = 0
            for _, cls in ipairs(all("Class")) do
                local full = name(cls)
                if full:find("/Script/GameLogic.", 1, true) or full:find("/Script/ControlMapper.", 1, true) then
                    local fns = {}
                    pcall(function()
                        cls:ForEachFunction(function(fn) fns[#fns + 1] = fn:GetFName():ToString() end)
                    end)
                    table.sort(fns)
                    n = n + 1
                    log("module class " .. full .. " functions (" .. #fns .. "): " .. table.concat(fns, ", "))
                end
            end
            log("module classes listed: " .. n)
        end)

        local locals = localControllers()
        if #locals ~= 1 or not valid(get(locals[1], "Pawn")) then
            log("ABORT: expected exactly one local player controller with a pawn, found " .. #locals)
            running = false
            return
        end

        local gms = UEHelpers.GetGameMapsSettings()
        if get(gms, "bUseSplitscreen") ~= true then
            log("bUseSplitscreen was not true; setting it true for this run")
            gms.bUseSplitscreen = true
        end

        log("create: GameplayStatics:CreatePlayer(pc1, 1, true)")
        created = UEHelpers.GetGameplayStatics():CreatePlayer(locals[1], 1, true)
        log("create: returned " .. name(created))
        snapshot("create+0", true)

        -- v2: put the guest next to the host so both stand in the same loaded area.
        -- Same engine call the stock SplitScreenMod uses for its teleport.
        local function placeGuest(tag)
            local hostPawn = get(locals[1], "Pawn")
            local guestPawn = get(created, "Pawn")
            if not valid(hostPawn) or not valid(guestPawn) then
                log("place " .. tag .. ": host or guest pawn missing; skipped")
                return
            end
            local loc = hostPawn:K2_GetActorLocation()
            local r = hostPawn:K2_GetActorRotation()
            local target = { X = loc.X + 150.0, Y = loc.Y, Z = loc.Z + 20.0 }
            local hit = {}
            local ok = guestPawn:K2_SetActorLocationAndRotation(target, r, false, hit, true)
            log("place " .. tag .. ": guest -> " .. vec3(target) .. " result " .. tostring(ok))
        end
        placeGuest("create+0")
        after(1500, function() placeGuest("create+1.5s") end)

        -- v15: the slot experiment. The probe publishes both wizards' addresses and the
        -- current holder of "the player" slot in slot_state.txt; the external helper
        -- (tools/slot_writer.py) writes the slot when the phase asks for it. The probe
        -- itself writes no game memory. Owner of the write: the helper. Rollback: the
        -- game clears the slot when the guest is removed, then the helper gives it to
        -- the host again.
        local SLOT_DIR = "ue4ss/Mods/HLSplitProbe/"
        local function addrOf(o)
            if not valid(o) then return 0 end
            local ok, a = pcall(function() return o:GetAddress() end)
            if ok and type(a) == "number" then return a end
            return 0
        end
        local bipedCdo = nil
        pcall(function() bipedCdo = StaticFindObject("/Script/Phoenix.Default__Biped_Player") end)
        local function slotObj()
            local r = nil
            pcall(function() r = bipedCdo:GetTheBipedPlayer() end)
            return r
        end
        local hostAddr = addrOf(get(locals[1], "Pawn"))
        local guestAddr = addrOf(get(created, "Pawn"))
        local function slotOwner()
            local a = addrOf(slotObj())
            if a == 0 then return "none" end
            if a == hostAddr then return "HOST" end
            if a == guestAddr then return "guest" end
            return "other"
        end
        local slotPhase, slotStop = "wait", false
        log(string.format("slot: host pawn %.0f guest pawn %.0f holder %s", hostAddr, guestAddr, slotOwner()))
        -- v16: the state file is written on the game thread only. Until the per-frame
        -- hook runs, a background loop queues the write; once the hook runs, the host's
        -- frames write it and the background loop ends (probe 19 showed signs of the
        -- Lua state being used from two threads at once).
        local hookTicking = false
        local lastPublish = -1.0
        local function publishSlot()
            lastPublish = os.clock()
            pcall(function()
                local f = io.open(SLOT_DIR .. "slot_state.txt", "w")
                if f then
                    f:write(string.format("%s %.0f %.0f %.0f\n", slotPhase, hostAddr, guestAddr, addrOf(slotObj())))
                    f:close()
                end
            end)
        end
        LoopAsync(100, function()
            if slotStop or hookTicking then return true end
            ExecuteInGameThread(function()
                if not hookTicking then publishSlot() end
            end)
            return false
        end)
        local function logAck(tag)
            local text = "<no slot_ack.txt>"
            local f = io.open(SLOT_DIR .. "slot_ack.txt", "r")
            if f then text = (f:read("a") or ""):gsub("%s+$", ""):gsub("\n", " | "); f:close() end
            log("slot " .. tag .. ": holder " .. slotOwner() .. "; helper says: " .. text)
        end
        after(6000, function() slotPhase = "swap"; log("slot: asking the helper to give the slot to the host") end)
        after(8500, function() logAck("after swap request") end)
        after(CREATE_HOLD_MS - 300, function() logAck("just before the remove") end)
        after(CREATE_HOLD_MS + 1000, function() slotPhase = "restore_host"; log("slot: asking the helper to restore the host after the remove") end)
        after(CREATE_HOLD_MS + 4000, function() logAck("after restore request") end)
        after(CREATE_HOLD_MS + 6500, function() slotPhase = "done" end)
        after(CREATE_HOLD_MS + 7500, function() slotStop = true end)

        -- v3: short position lines every 5 s, so pad input on either wizard shows up.
        local function track(tag)
            local hp = get(locals[1], "Pawn")
            local gp = get(created, "Pawn")
            log("track " .. tag
                .. " host " .. vec3(call(hp, "K2_GetActorLocation")) .. " vel " .. vec3(call(hp, "GetVelocity"))
                .. " | guest " .. vec3(call(gp, "K2_GetActorLocation")) .. " vel " .. vec3(call(gp, "GetVelocity"))
                .. " | hostMode " .. tostring(get(get(hp, "CharacterMovement"), "MovementMode"))
                .. " guestMode " .. tostring(get(get(gp, "CharacterMovement"), "MovementMode"))
                .. " levels " .. tostring(count(get(UEHelpers.GetWorld(), "Levels")))
                .. " slot " .. tostring(slotOwner()))
        end
        for t = 5000, CREATE_HOLD_MS - 2000, 2500 do
            after(t, function() track(string.format("+%.1fs", t / 1000)) end)
        end

        -- v4: input objects of both controllers, a few seconds after the create.
        after(3000, function()
            for i, pc in ipairs(localControllers()) do
                local pi = get(pc, "PlayerInput")
                local pawn = get(pc, "Pawn")
                log("input pc[" .. i .. "] " .. name(pc))
                log("input pc[" .. i .. "]   PlayerInput " .. name(pi) .. " chain: " .. chain(pi))
                log("input pc[" .. i .. "]   controller InputComponent " .. name(get(pc, "InputComponent")))
                log("input pc[" .. i .. "]   pawn InputComponent " .. name(get(pawn, "InputComponent")))
                log("input pc[" .. i .. "]   pawn inputEnabled-ish: bBlockInput=" .. tostring(get(pawn, "bBlockInput"))
                    .. " AutoPossessPlayer=" .. tostring(get(pawn, "AutoPossessPlayer"))
                    .. " AutoReceiveInput=" .. tostring(get(pawn, "AutoReceiveInput")))
            end
        end)

        -- v5: function lists by walking class chains of live objects (no class search),
        -- stopping at plain engine classes.
        local STOP = { Character = true, Pawn = true, Actor = true, Object = true, PlayerInput = true,
            ActorComponent = true, InputComponent = true, CharacterMovementComponent = true,
            PlayerController = true, SceneComponent = true }
        local listed = {}
        local function listChain(label, o)
            if not valid(o) then log("fnlist " .. label .. ": <none>") return end
            pcall(function()
                local c, n = o:GetClass(), 0
                while valid(c) and n < 8 do
                    local cn = c:GetFName():ToString()
                    if STOP[cn] then break end
                    if not listed[cn] then
                        listed[cn] = true
                        local fns = {}
                        pcall(function() c:ForEachFunction(function(fn) fns[#fns + 1] = fn:GetFName():ToString() end) end)
                        table.sort(fns)
                        log("fnlist " .. label .. " " .. cn .. " (" .. #fns .. "): " .. table.concat(fns, ", "))
                    end
                    c = c:GetSuperStruct()
                    n = n + 1
                end
            end)
        end

        local function moveState(tag, who, pc)
            local pawn = get(pc, "Pawn")
            local mv = get(pawn, "CharacterMovement")
            log("move " .. tag .. " " .. who
                .. " mvClass " .. chain(mv)
                .. " | mode " .. tostring(get(mv, "MovementMode"))
                .. " maxWalk " .. tostring(get(mv, "MaxWalkSpeed"))
                .. " mvActive " .. tostring(call(mv, "IsActive"))
                .. " mvTick " .. tostring(call(mv, "IsComponentTickEnabled"))
                .. " actorTick " .. tostring(call(pawn, "IsActorTickEnabled"))
                .. " timeDilation " .. tostring(get(pawn, "CustomTimeDilation"))
                .. " lastInput " .. vec3(call(pawn, "GetLastMovementInputVector"))
                .. " pendingInput " .. vec3(call(pawn, "GetPendingMovementInputVector"))
                .. " moveIgnored " .. tostring(call(pc, "IsMoveInputIgnored"))
                .. " isPlayerControlled " .. tostring(call(pawn, "IsPlayerControlled"))
                .. " isLocallyControlled " .. tostring(call(pawn, "IsLocallyControlled")))
        end

        local function components(who, pc)
            local pawn = get(pc, "Pawn")
            pcall(function()
                local base = StaticFindObject("/Script/Engine.ActorComponent")
                local arr = pawn:K2_GetComponentsByClass(base)
                local out = {}
                for i = 1, #arr do
                    local comp = arr[i]
                    if valid(comp) then
                        out[#out + 1] = comp:GetClass():GetFName():ToString()
                            .. "[" .. (call(comp, "IsActive") and "A" or "a")
                            .. (call(comp, "IsComponentTickEnabled") and "T" or "t") .. "]"
                    end
                end
                table.sort(out)
                log("components " .. who .. " (" .. #out .. "): " .. table.concat(out, ", "))
            end)
        end

        after(4000, function()
            local hostPc = locals[1]
            moveState("idle", "host", hostPc)
            moveState("idle", "guest", created)
            components("host", hostPc)
            components("guest", created)
            listChain("pawn", get(hostPc, "Pawn"))
            listChain("movement", get(get(hostPc, "Pawn"), "CharacterMovement"))
            listChain("playerInput", get(hostPc, "PlayerInput"))
            listChain("pawnInputComponent", get(get(hostPc, "Pawn"), "InputComponent"))
            listChain("controller", hostPc)
        end)

        -- v6: parameter lists of the candidate functions, read from reflection.
        local TYPES = { "FloatProperty", "StructProperty", "BoolProperty", "ObjectProperty", "IntProperty",
            "ByteProperty", "NameProperty", "EnumProperty", "ClassProperty", "StrProperty", "ArrayProperty" }
        local function propType(p)
            for _, tn in ipairs(TYPES) do
                local ok, r = pcall(function() return p:IsA(PropertyTypes[tn]) end)
                if ok and r then return tn end
            end
            return "?"
        end
        local WANT = { SetWorldSpeedAndDirection = true, SetWorldSpeed = true, SetDesiredDirection = true,
            SetTargetSpeed = true, ProcessStick = true, RequestStick = true, ClearStick = true,
            GetGameLogicObject = true, ExecuteAbilityByClass = true, GetTargetSpeed = true,
            GetDesiredDirection = true, GetWorldSpeed = true,
            SetPlayerPawn = true, GetPlayerPawn = true, RegisterInterestPointActor = true,
            UnregisterInterestPointActor = true, GetPlayerCameraStackManager = true,
            ForceSetPlayerCameraArmRotation = true, GetPlayerCameraArmRotation = true,
            SafeTeleportTo = true, StopPlayerInput = true, RestorePlayerInput = true }
        local sig = {}
        local function readSigs(o)
            if not valid(o) then return end
            pcall(function()
                local c, n = o:GetClass(), 0
                while valid(c) and n < 10 do
                    c:ForEachFunction(function(fn)
                        local fname = fn:GetFName():ToString()
                        if WANT[fname] and not sig[fname] then
                            local ps = {}
                            pcall(function()
                                fn:ForEachProperty(function(p)
                                    ps[#ps + 1] = { name = p:GetFName():ToString(), type = propType(p) }
                                end)
                            end)
                            sig[fname] = ps
                            local parts = {}
                            for _, p in ipairs(ps) do parts[#parts + 1] = p.type .. " " .. p.name end
                            log("sig " .. c:GetFName():ToString() .. ":" .. fname .. "(" .. table.concat(parts, ", ") .. ")")
                        end
                    end)
                    c = c:GetSuperStruct()
                    n = n + 1
                end
            end)
        end

        local canDrive = false
        after(5000, function()
            local hp = get(locals[1], "Pawn")
            local gp = get(created, "Pawn")
            readSigs(hp)
            readSigs(get(hp, "InputComponent"))
            local hl = call(get(hp, "InputComponent"), "GetGameLogicObject")
            local gl = call(get(gp, "InputComponent"), "GetGameLogicObject")
            log("gameLogic host " .. name(hl) .. " chain: " .. chain(hl))
            log("gameLogic guest " .. name(gl) .. " chain: " .. chain(gl))
            local a, b = sig["SetTargetSpeed"], sig["SetDesiredDirection"]
            canDrive = a ~= nil and b ~= nil and #a == 1 and a[1].type == "FloatProperty"
                and #b == 1 and b[1].type == "StructProperty"
            log("drive precondition (SetTargetSpeed(float) and SetDesiredDirection(struct)): " .. tostring(canDrive))
        end)

        -- v6: drive with the game's own locomotion setters, guest first, then host as control.
        -- Only runs when the two signatures have the expected simple shape. Owner: this probe.
        -- v7: signatures observed in probe 6 on build 26175237:
        --   Biped_Player:RequestStick(float StickX, float StickY)
        --   Ambulatory_Character:SetWorldSpeedAndDirection(float WorldSpeed, FVector WorldDirection)
        -- Each stage runs only if the live signature still has that shape.
        local function shape(fname, types)
            local s = sig[fname]
            if s == nil or #s ~= #types then return false end
            for i, t in ipairs(types) do if s[i].type ~= t then return false end end
            return true
        end
        local function stage(label, fromMs, toMs, okFn, pcOf, fn, stopFn)
            after(fromMs - 100, function() log("drive " .. label .. " from +" .. fromMs / 1000 .. " s to +" .. toMs / 1000 .. " s, allowed=" .. tostring(okFn())) end)
            for t = fromMs, toMs, 50 do
                after(t, function()
                    local p = get(pcOf(), "Pawn")
                    if okFn() and valid(p) then fn(p) end
                end)
            end
            after(toMs + 100, function()
                local p = get(pcOf(), "Pawn")
                if okFn() and valid(p) and stopFn then pcall(function() stopFn(p) end) end
            end)
        end
        local stickOk = function() return shape("RequestStick", { "FloatProperty", "FloatProperty" }) end
        local speedOk = function() return shape("SetWorldSpeedAndDirection", { "FloatProperty", "StructProperty" }) end
        local guestPc = function() return created end
        local hostPc = function() return locals[1] end

        -- v13: three tests taken from the Creator Kit map (KIT_MAP.md). Every call is
        -- made only if the function exists on this build with the expected parameters.
        -- Owner: this probe. Rollback: the guest is removed at the end; the UI pawn is
        -- set back to the host by the test itself; the interest point is unregistered.
        local uiMgr, streamMgr, camStatics = nil, nil, nil
        local function typesOf(fname)
            local s, parts = sig[fname], {}
            if s == nil then return "<not found>" end
            for _, p in ipairs(s) do parts[#parts + 1] = p.type .. " " .. p.name end
            return "(" .. table.concat(parts, ", ") .. ")"
        end
        after(5200, function()
            pcall(function() uiMgr = FindFirstOf("UIManager") end)
            pcall(function() streamMgr = FindFirstOf("AvaStreamingManager") end)
            pcall(function() camStatics = StaticFindObject("/Script/CameraStack.Default__CameraStackStatics") end)
            log("kit objects: UIManager " .. name(uiMgr) .. " | AvaStreamingManager " .. name(streamMgr)
                .. " | CameraStackStatics " .. name(camStatics))
            readSigs(uiMgr); readSigs(streamMgr); readSigs(camStatics)
            for _, f in ipairs({ "SetPlayerPawn", "GetPlayerPawn", "RegisterInterestPointActor",
                "UnregisterInterestPointActor", "GetPlayerCameraStackManager",
                "ForceSetPlayerCameraArmRotation", "GetPlayerCameraArmRotation", "SafeTeleportTo" }) do
                log("kit sig " .. f .. typesOf(f))
            end
        end)

        local camOk = function()
            return valid(camStatics)
                and shape("GetPlayerCameraArmRotation", { "ObjectProperty", "IntProperty", "StructProperty" })
                and shape("ForceSetPlayerCameraArmRotation", { "ObjectProperty", "IntProperty", "StructProperty" })
        end

        -- v14: the three one-off kit tests from probe 16 are switched off.
        local KIT_TESTS = false
        if KIT_TESTS then
        -- Test 1: UI pawn.
        after(7000, function()
            local hostPawn = get(locals[1], "Pawn")
            if not valid(uiMgr) or not shape("GetPlayerPawn", { "ObjectProperty" }) then
                log("test1 UI pawn: skipped (manager or GetPlayerPawn missing)") return
            end
            log("test1 UI pawn before: " .. name(uiMgr:GetPlayerPawn()))
            if shape("SetPlayerPawn", { "ObjectProperty" }) then
                uiMgr:SetPlayerPawn(hostPawn)
                log("test1 UI pawn after SetPlayerPawn(host): " .. name(uiMgr:GetPlayerPawn()))
            else
                log("test1 UI pawn: SetPlayerPawn has another shape; not called")
            end
        end)
        after(11000, function()
            if valid(uiMgr) and shape("GetPlayerPawn", { "ObjectProperty" }) then
                log("test1 UI pawn 4 s later: " .. name(uiMgr:GetPlayerPawn()))
            end
        end)

        -- Test 2: guest camera through the camera plugin's player-index helpers.
        local yaw0 = 0.0
        after(12000, function()
            if valid(camStatics) and shape("GetPlayerCameraStackManager", { "ObjectProperty", "IntProperty", "ObjectProperty" }) then
                log("test2 camera manager index 0: " .. name(camStatics:GetPlayerCameraStackManager(locals[1], 0)))
                log("test2 camera manager index 1: " .. name(camStatics:GetPlayerCameraStackManager(locals[1], 1)))
            else
                log("test2: GetPlayerCameraStackManager missing or another shape")
            end
            if not camOk() then log("test2 camera: skipped (helpers missing or another shape)") return end
            local r0 = camStatics:GetPlayerCameraArmRotation(locals[1], 0)
            local r1 = camStatics:GetPlayerCameraArmRotation(locals[1], 1)
            log("test2 arm rotation index 0 " .. rot(r0) .. " | index 1 " .. rot(r1))
            yaw0 = r1.Yaw
        end)
        for step = 0, 40 do
            after(14000 + step * 100, function()
                if camOk() then
                    camStatics:ForceSetPlayerCameraArmRotation(locals[1], 1,
                        { Pitch = -10.0, Yaw = yaw0 + step * 4.0, Roll = 0.0 })
                end
            end)
        end
        after(18500, function()
            if not camOk() then return end
            log("test2 after sweep: index 0 " .. rot(camStatics:GetPlayerCameraArmRotation(locals[1], 0))
                .. " | index 1 " .. rot(camStatics:GetPlayerCameraArmRotation(locals[1], 1))
                .. " (asked for yaw " .. string.format("%.1f", yaw0 + 160.0) .. ")")
        end)

        -- Test 3: streaming interest point on the host, then send the guest far away.
        -- Control: in probe 1 the wizard without the registration lost the ground within
        -- 8 to 12 s at this distance.
        local FAR = { X = 389295.8, Y = -519937.4, Z = -81663.6 }  -- the shop from probe 1, 100 units up
        local registered = false
        after(20000, function()
            local hostPawn = get(locals[1], "Pawn")
            if valid(streamMgr) and shape("RegisterInterestPointActor", { "ObjectProperty" }) then
                streamMgr:RegisterInterestPointActor(hostPawn)
                registered = true
                log("test3 RegisterInterestPointActor(host) called")
            else
                log("test3: RegisterInterestPointActor missing or another shape " .. typesOf("RegisterInterestPointActor") .. "; guest is still sent away as a control")
            end
        end)
        after(25000, function()
            local gp = get(created, "Pawn")
            if not valid(gp) then return end
            local hit = {}
            local ok = gp:K2_SetActorLocation(FAR, false, hit, true)
            log("test3 guest sent to " .. vec3(FAR) .. " result " .. tostring(ok))
        end)
        after(CREATE_HOLD_MS - 1500, function()
            local hostPawn = get(locals[1], "Pawn")
            if registered and valid(streamMgr) and shape("UnregisterInterestPointActor", { "ObjectProperty" }) then
                streamMgr:UnregisterInterestPointActor(hostPawn)
                log("test3 UnregisterInterestPointActor(host) called")
            end
        end)

        end -- KIT_TESTS

        -- v14: while the guest is pad-driven, stop the host's own input so the same pad
        -- does not move both wizards. Uses the game's StopPlayerInput / RestorePlayerInput
        -- on the host, only if both take no parameters. Rollback: restored before the remove.
        -- v15: part A (until PART_B_MS) leaves the host playable and the guest idle;
        -- part B stops the host's input and lets the pad drive the guest.
        local PART_B_MS = 40000
        local padActive = false
        local hostStopped = false
        local function noArgs(fname)
            return shape(fname, {}) or shape(fname, { "BoolProperty" })
        end
        after(PART_B_MS, function()
            padActive = true
            local hp = get(locals[1], "Pawn")
            log("part B: pad now drives the guest. host input: StopPlayerInput" .. typesOf("StopPlayerInput") .. " RestorePlayerInput" .. typesOf("RestorePlayerInput"))
            if valid(hp) and noArgs("StopPlayerInput") and noArgs("RestorePlayerInput") then
                hp:StopPlayerInput()
                hostStopped = true
                log("host input: StopPlayerInput called on the host")
            else
                log("host input: not stopped (functions missing or with parameters)")
            end
        end)
        after(CREATE_HOLD_MS - 1200, function()
            local hp = get(locals[1], "Pawn")
            if hostStopped and valid(hp) then
                hp:RestorePlayerInput()
                log("host input: RestorePlayerInput called on the host")
            end
        end)

        -- v8: the guest follows one pad's left stick. An external writer
        -- (hogwarts-coop/tools/pad_writer.py) puts the XInput state of all four slots in
        -- Mods/HLSplitProbe/pad_state.txt; this loop reads it about 20 times a second.
        -- Guest pad = the highest connected slot. Right stick is tried as look input.
        -- Owner: this probe. It stops when the guest is removed.
        local PAD_FILE = "Mods/HLSplitProbe/pad_state.txt"
        local DEADZONE, MAX_SPEED = 0.2, 300.0  -- 300 looked right in probe 7; 600 made her run (probe 17)
        local padStop = false
        local moving = false
        local lastDir = { X = 1.0, Y = 0.0, Z = 0.0 }
        local loggedSlot, readFails, applied = nil, 0, 0
        local looks = 0

        local PAD_CANDIDATES = { PAD_FILE, "ue4ss/" .. PAD_FILE }
        local padPath = nil
        local function readPad()
            local f = nil
            if padPath then
                f = io.open(padPath, "r")
            else
                for _, cand in ipairs(PAD_CANDIDATES) do
                    f = io.open(cand, "r")
                    if f then padPath = cand; break end
                end
            end
            if not f then return nil end
            local text = f:read("a")
            f:close()
            local best = nil
            for line in (text or ""):gmatch("[^\n]+") do
                local i, c, lx, ly, rx, ry = line:match("^(%d) (%d) (%S+) (%S+) (%S+) (%S+)")
                if c == "1" then
                    best = { slot = tonumber(i), lx = tonumber(lx), ly = tonumber(ly), rx = tonumber(rx), ry = tonumber(ry) }
                end
            end
            return best
        end

        -- v11: engine-side routing test. While the guest exists, set the engine's
        -- bOffsetPlayerGamepadIds, which sends gamepad N to player N+1. The probe's own
        -- pad drive is OFF in this version, so the guest only moves if the game's input
        -- reaches her. Owner: this probe. Rollback: the flag is set back before the remove.
        -- v12: OFFSET_TEST off. Plain create and hold, to test whether two pads that
        -- Windows presents as two different XInput slots are routed one per player.
        local PAD_DRIVE = true
        local OFFSET_TEST = false
        after(5200, function()
            if not OFFSET_TEST then log("offset: test disabled; bOffsetPlayerGamepadIds left at " .. tostring(get(UEHelpers.GetGameMapsSettings(), "bOffsetPlayerGamepadIds"))) return end
            local gms = UEHelpers.GetGameMapsSettings()
            gms.bOffsetPlayerGamepadIds = true
            log("offset: bOffsetPlayerGamepadIds set to " .. tostring(get(gms, "bOffsetPlayerGamepadIds")))
        end)
        after(CREATE_HOLD_MS - 800, function()
            if not OFFSET_TEST then return end
            local gms = UEHelpers.GetGameMapsSettings()
            gms.bOffsetPlayerGamepadIds = false
            log("offset: bOffsetPlayerGamepadIds restored to " .. tostring(get(gms, "bOffsetPlayerGamepadIds")))
        end)

        -- v16: one step of pad control for the guest. Driven once per frame by the
        -- guest controller's Blueprint ReceiveTick (hooked below); a 50 ms loop is the
        -- fallback if the hook never fires. Camera speed is scaled by frame time.
        local lastPad, lastPadRead = nil, -1.0
        local function pollPad()
            local now = os.clock()
            if now - lastPadRead < 0.012 then return lastPad end
            lastPadRead = now
            local pad = readPad()
            if pad then lastPad = pad else readFails = readFails + 1 end
            return lastPad
        end
        local function driveStep(pad, dt)
            if padStop or not padActive or not pad or not speedOk() then return end
            local p = get(created, "Pawn")
            if not valid(p) then return end
            if loggedSlot ~= pad.slot then
                loggedSlot = pad.slot
                log("pad: guest follows XInput slot " .. pad.slot)
            end
            local armYaw = nil
            if camOk() then
                local arm = camStatics:GetPlayerCameraArmRotation(locals[1], 1)
                armYaw = arm.Yaw
                local rx = math.abs(pad.rx) > DEADZONE and pad.rx or 0.0
                local ry = math.abs(pad.ry) > DEADZONE and pad.ry or 0.0
                if rx ~= 0.0 or ry ~= 0.0 then
                    local newYaw = arm.Yaw + rx * 150.0 * dt
                    local newPitch = math.max(-70.0, math.min(50.0, arm.Pitch + ry * 90.0 * dt))
                    camStatics:ForceSetPlayerCameraArmRotation(locals[1], 1,
                        { Pitch = newPitch, Yaw = newYaw, Roll = 0.0 })
                    armYaw = newYaw
                    looks = looks + 1
                end
            end
            local mag = math.sqrt(pad.lx * pad.lx + pad.ly * pad.ly)
            if mag > DEADZONE then
                local yaw = math.rad(armYaw or created:GetControlRotation().Yaw)
                local fx, fy = math.cos(yaw), math.sin(yaw)
                local dx = fx * pad.ly - fy * pad.lx
                local dy = fy * pad.ly + fx * pad.lx
                local len = math.sqrt(dx * dx + dy * dy)
                lastDir = { X = dx / len, Y = dy / len, Z = 0.0 }
                p:SetWorldSpeedAndDirection(math.min(mag, 1.0) * MAX_SPEED, lastDir)
                moving = true
                applied = applied + 1
            elseif moving then
                p:SetWorldSpeedAndDirection(0.0, lastDir)
                moving = false
            end
        end

        -- v16: per-frame hook. ReceiveTick of the player controller Blueprint runs for
        -- both controllers; the guest's drives her pad step, both feed a logger that
        -- records every movement-mode change (walking 1, falling 3, ...) with the slot
        -- holder at that moment. Owner: this probe. Rollback: unregistered before the remove.
        local TICK_PATH = "/Game/Pawn/Player/BP_Phoenix_Player_Controller.BP_Phoenix_Player_Controller_C:ReceiveTick"
        local tickPre, tickPost = nil, nil
        local tickCalls, guestTicks = 0, 0
        local lastMode = {}
        local guestPcAddr, hostPcAddr = addrOf(created), addrOf(locals[1])
        local createClock = os.clock()
        local function onTick(ctx, delta)
            tickCalls = tickCalls + 1
            local pc = ctx:get()
            local a = addrOf(pc)
            local who = (a == guestPcAddr and "guest") or (a == hostPcAddr and "host") or nil
            if not who then return end
            if who == "host" then
                hookTicking = true
                if not slotStop and os.clock() - lastPublish >= 0.1 then publishSlot() end
            end
            local pawn = get(pc, "Pawn")
            local mode = get(get(pawn, "CharacterMovement"), "MovementMode")
            if mode ~= nil and mode ~= lastMode[who] then
                if lastMode[who] ~= nil then
                    log(string.format("mode %s %s -> %s at +%.2fs pos %s slot %s", who, tostring(lastMode[who]),
                        tostring(mode), os.clock() - createClock, vec3(call(pawn, "K2_GetActorLocation")), slotOwner()))
                end
                lastMode[who] = mode
            end
            if who == "guest" and padActive and not padStop then
                guestTicks = guestTicks + 1
                local dt = 1.0 / 60.0
                pcall(function() dt = delta:get() end)
                if type(dt) ~= "number" or dt <= 0.0 or dt > 0.1 then dt = 1.0 / 60.0 end
                driveStep(pollPad(), dt)
            end
        end
        after(5200, function()
            if not PAD_DRIVE then log("pad control disabled in this version") return end
            local ok, a, b = pcall(RegisterHook, TICK_PATH, function(ctx, delta)
                local fine, err = pcall(onTick, ctx, delta)
                if not fine and tickCalls < 5 then log("tick hook error: " .. tostring(err)) end
            end)
            if ok then
                tickPre, tickPost = a, b
                log("tick hook registered on BP_Phoenix_Player_Controller_C:ReceiveTick")
            else
                log("tick hook could not be registered: " .. tostring(a))
            end
        end)
        after(PART_B_MS + 1500, function()
            log(string.format("tick hook: %d calls so far, %d guest frames since part B", tickCalls, guestTicks))
            if guestTicks > 0 then return end
            log("fallback: no guest frames from the hook; driving from a 50 ms loop")
            LoopAsync(50, function()
                if padStop then return true end
                ExecuteInGameThread(function() pcall(driveStep, pollPad(), 0.05) end)
                return false
            end)
        end)
        after(CREATE_HOLD_MS - 500, function()
            padStop = true
            local p = get(created, "Pawn")
            if valid(p) and moving then pcall(function() p:SetWorldSpeedAndDirection(0.0, lastDir) end) end
            log(string.format("pad control stopped; hook calls %d, guest frames %d, look calls %d, walk calls %d, file read misses %d, path %s",
                tickCalls, guestTicks, looks, applied, readFails, tostring(padPath)))
        end)
        -- The host's frames keep publishing the slot state for the helper's restore after
        -- the remove, and keep logging the host's movement modes; unhook after that.
        after(CREATE_HOLD_MS + 7700, function()
            if tickPre then
                local ok, err = pcall(UnregisterHook, TICK_PATH, tickPre, tickPost)
                log("tick hook unregistered: " .. tostring(ok) .. (ok and "" or (" " .. tostring(err))))
            end
        end)

        after(300, function() snapshot("create+0.3s", false) end)
        after(1000, function() snapshot("create+1s", false) end)
        after(3000, function() snapshot("create+3s", false) end)
        after(8000, function() snapshot("create+8s", false) end)
        after(CREATE_HOLD_MS, function()
            -- A failing snapshot must never skip the remove (it did in probe 19).
            local ok, err = pcall(snapshot, "before-remove", false)
            if not ok then log("snapshot before-remove failed: " .. tostring(err)) end
            removeCreated()
            ok, err = pcall(snapshot, "remove+0", false)
            if not ok then log("snapshot remove+0 failed: " .. tostring(err)) end
        end)
        after(CREATE_HOLD_MS + 300, function() snapshot("remove+0.3s", false) end)
        after(CREATE_HOLD_MS + 1000, function() snapshot("remove+1s", false) end)
        after(CREATE_HOLD_MS + 3000, function() snapshot("remove+3s", false) end)
        after(CREATE_HOLD_MS + 8000, function()
            local ok, err = pcall(snapshot, "remove+8s", false)
            if not ok then log("snapshot remove+8s failed: " .. tostring(err)) end
            log("SEQUENCE COMPLETE")
            running = false
        end)
    end)
end

-- v18: view-only sequence (Ctrl+Alt+I). Create, place, read each player's screen area, remove at 15 s.
-- No per-frame hook, no pad drive, no slot helper.
local function tryRead(label, fn)
    local ok, r = pcall(fn)
    log("  " .. label .. " -> " .. (ok and tostring(r) or ("error " .. tostring(r))))
end

local function viewDetail(tag)
    log("=== VIEWDETAIL " .. tag)
    local vp = UEHelpers.GetGameViewportClient()
    tryRead("vp.ActiveSplitscreenType:get()", function() return vp.ActiveSplitscreenType:get() end)
    tryRead("vp.ActiveSplitscreenType num", function() return tonumber(vp.ActiveSplitscreenType) end)
    tryRead("vp.bDisableSplitScreenOverride:get()", function() return vp.bDisableSplitScreenOverride:get() end)
    tryRead("vp.SplitscreenInfo count", function() return #vp.SplitscreenInfo end)
    local gs = UEHelpers.GetGameplayStatics()
    tryRead("GameplayStatics:IsSplitscreenForceDisabled", function() return gs:IsSplitscreenForceDisabled(UEHelpers.GetWorld()) end)
    for i, lp in ipairs(all("LocalPlayer")) do
        tryRead("lp[" .. i .. "] Origin.X/Y", function() return string.format("%.3f %.3f", lp.Origin.X, lp.Origin.Y) end)
        tryRead("lp[" .. i .. "] Size.X/Y", function() return string.format("%.3f %.3f", lp.Size.X, lp.Size.Y) end)
        tryRead("lp[" .. i .. "] ViewportClient", function() return name(lp.ViewportClient) end)
        tryRead("lp[" .. i .. "] AspectRatioAxisConstraint", function() return lp.AspectRatioAxisConstraint end)
    end
    for i, pc in ipairs(all("PlayerController")) do
        local pawn = get(pc, "Pawn")
        if valid(pawn) then
            tryRead("pc[" .. i .. "] project own wizard (whole screen)", function()
                local out = {}
                local ok = pc:ProjectWorldLocationToScreen(pawn:K2_GetActorLocation(), out, false)
                return tostring(ok) .. " " .. vec2(out)
            end)
            tryRead("pc[" .. i .. "] project own wizard (own view)", function()
                local out = {}
                local ok = pc:ProjectWorldLocationToScreen(pawn:K2_GetActorLocation(), out, true)
                return tostring(ok) .. " " .. vec2(out)
            end)
        end
    end
    -- v22: publish the local players' addresses (GameInstance order) for tools/lp_reader.py.
    pcall(function()
        local arr = UEHelpers.GetGameInstance().LocalPlayers
        local f0 = io.open("ue4ss/Mods/HLSplitProbe/lp_addrs.txt", "a")
        if f0 then f0:write(string.format("vp_%s %.0f\n", (tag:gsub("[^%w%+%-]", "_")), vp:GetAddress())) f0:close() end
        local parts = { (tag:gsub("[^%w%+%-]", "_")) }
        for i = 1, #arr do parts[#parts + 1] = string.format("%.0f", arr[i]:GetAddress()) end
        local f = io.open("ue4ss/Mods/HLSplitProbe/lp_addrs.txt", "a")
        if f then f:write(table.concat(parts, " ") .. "\n") f:close() end
        log("  lp addresses published: " .. table.concat(parts, " "))
    end)
    -- v20: player order as the engine sees it.
    local world = UEHelpers.GetWorld()
    for idx = 0, 2 do
        tryRead("GetPlayerController(" .. idx .. ")", function()
            local pc = gs:GetPlayerController(world, idx)
            if not valid(pc) then return "<none>" end
            return name(pc) .. " id " .. tostring(gs:GetPlayerControllerID(pc))
                .. " pawn " .. name(get(pc, "Pawn"))
        end)
        tryRead("GetPlayerControllerFromID(" .. idx .. ")", function() return name(gs:GetPlayerControllerFromID(world, idx)) end)
        tryRead("GetPlayerCameraManager(" .. idx .. ")", function() return name(gs:GetPlayerCameraManager(world, idx)) end)
    end
    tryRead("UEHelpers.GetPlayerController", function() return name(UEHelpers.GetPlayerController()) end)
    tryRead("GameInstance LocalPlayers", function()
        local gi = UEHelpers.GetGameInstance()
        local arr = gi.LocalPlayers
        local parts = {}
        for i = 1, #arr do
            local lp = arr[i]
            parts[#parts + 1] = name(lp) .. " id " .. tostring(lp.ControllerId) .. " pc " .. name(lp.PlayerController)
        end
        return #arr .. ": " .. table.concat(parts, " | ")
    end)
    log("=== END VIEWDETAIL " .. tag)
end

local viewRunning = false
local function runViewOnly()
    if viewRunning or running then log("view: already running; ignored") return end
    viewRunning = true
    onGameThread(function()
        local locals = localControllers()
        if #locals ~= 1 then log("view: expected one local controller, found " .. #locals) viewRunning = false return end
        viewDetail("before")
        created = UEHelpers.GetGameplayStatics():CreatePlayer(locals[1], 1, true)
        log("view: created " .. name(created))
        local function place(tag)
            local hostPawn, guestPawn = get(locals[1], "Pawn"), get(created, "Pawn")
            if not valid(hostPawn) or not valid(guestPawn) then log("view place " .. tag .. ": pawn missing") return end
            local loc = hostPawn:K2_GetActorLocation()
            local ok = guestPawn:K2_SetActorLocationAndRotation({ X = loc.X + 150.0, Y = loc.Y, Z = loc.Z + 20.0 }, hostPawn:K2_GetActorRotation(), false, {}, true)
            log("view place " .. tag .. " result " .. tostring(ok))
        end
        place("+0")
        after(1500, function() place("+1.5s") end)
        after(3000, function() viewDetail("+3s") end)
        -- v24: the layout switch from inside the game (native/hlnative.dll), on the game thread.
        local NATIVE = "ue4ss\\Mods\\HLSplitProbe\\native\\hlnative.dll"
        local function nativeCall(fnName)
            local fn, err = package.loadlib(NATIVE, fnName)
            if not fn then log("native: loadlib " .. fnName .. " failed: " .. tostring(err)) return end
            local ok, e = pcall(fn)
            log("native: " .. fnName .. (ok and " called" or (" error " .. tostring(e))))
            pcall(function()
                local f = io.open("ue4ss/Mods/HLSplitProbe/native_out.txt", "r")
                if f then
                    local lines = {}
                    for l in f:lines() do lines[#lines + 1] = l end
                    f:close()
                    log("native: last report: " .. tostring(lines[#lines]))
                end
            end)
        end
        after(3300, function()
            local vp = UEHelpers.GetGameViewportClient()
            local f = io.open("ue4ss/Mods/HLSplitProbe/native_in.txt", "w")
            if f then f:write(string.format("%.0f\n", vp:GetAddress())) f:close() end
            nativeCall("hl_layout_enable")
            nativeCall("hl_layout_status")
        end)
        after(22500, function() nativeCall("hl_layout_disable") nativeCall("hl_layout_status") end)
        -- v19: force the engine to lay the views out again. Rollback: set back to false (also at the end).
        local gs = UEHelpers.GetGameplayStatics()
        local function forceDisable(v, tag)
            local ok, err = pcall(function() gs:SetForceDisableSplitscreen(UEHelpers.GetWorld(), v) end)
            log("view: SetForceDisableSplitscreen(" .. tostring(v) .. ") " .. tag .. " " .. (ok and "ok" or tostring(err)))
        end
        -- v21: give the slot to the host (external helper tools/slot_writer.py), then re-lay out.
        local function addrOf(o)
            if not valid(o) then return 0 end
            local ok, a = pcall(function() return o:GetAddress() end)
            if ok and type(a) == "number" then return a end
            return 0
        end
        local cdo = nil
        pcall(function() cdo = StaticFindObject("/Script/Phoenix.Default__Biped_Player") end)
        local function slotObj() local r = nil pcall(function() r = cdo:GetTheBipedPlayer() end) return r end
        local hostAddr = addrOf(get(locals[1], "Pawn"))
        local guestAddr = addrOf(get(created, "Pawn"))
        local function publish(phase)
            pcall(function()
                local f = io.open("ue4ss/Mods/HLSplitProbe/slot_state.txt", "w")
                if f then f:write(string.format("%s %.0f %.0f %.0f\n", phase, hostAddr, guestAddr, addrOf(slotObj()))) f:close() end
            end)
        end
        local function holder(tag)
            local a = addrOf(slotObj())
            log("view: slot " .. tag .. " -> " .. ((a == hostAddr and "HOST") or (a == guestAddr and "GUEST") or (a == 0 and "none") or "other"))
        end
        for t = 3500, 6500, 150 do after(t, function() publish("swap") end) end
        after(7000, function() holder("+7s") viewDetail("+7s slot swapped, old layout") end)
        after(8000, function() forceDisable(true, "+8s") end)
        after(10000, function() holder("+10s") viewDetail("+10s single") end)
        after(12000, function() forceDisable(false, "+12s") end)
        after(14000, function() holder("+14s") viewDetail("+14s split again") end)
        after(20000, function() forceDisable(false, "before-remove") removeCreated() end)
        for t = 20500, 23000, 150 do after(t, function() publish("restore_host") end) end
        after(24000, function() holder("after-remove") viewDetail("after-remove") publish("done") log("VIEW SEQUENCE COMPLETE") viewRunning = false end)
    end)
end
RegisterKeyBind(Key.I, { ModifierKey.CONTROL }, runViewOnly)

-- v26: own pad per player (Ctrl+Alt+K). Create the guest, place her, run the engine's layout
-- (native module), then turn off the engine console variable that sends every gamepad to
-- player 0 (Slate.ForceRerouteAllInputToPlayerZero, found in the kit's Slate module and
-- present in the game; GAME_MAP / PADS finding). 40 s of free play with positions logged,
-- then the variable goes back to its original value, the guest is removed and the layout
-- restored. Owned changes: the console variable and the layout slot, both rolled back.
local CVAR = "Slate.ForceRerouteAllInputToPlayerZero"
local padSplitRunning = false
local function runPadSplit()
    if padSplitRunning or viewRunning or running then log("padsplit: already running; ignored") return end
    padSplitRunning = true
    onGameThread(function()
        local locals = localControllers()
        if #locals ~= 1 then log("padsplit: expected one local controller, found " .. #locals) padSplitRunning = false return end
        local ksl = nil
        pcall(function() ksl = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary") end)
        local function readCvar()
            local out = {}
            for _, fn in ipairs({ "GetConsoleVariableIntValue", "GetConsoleVariableBoolValue" }) do
                local ok, r = pcall(function() return ksl[fn](ksl, CVAR) end)
                out[#out + 1] = fn .. "=" .. (ok and tostring(r) or "error")
            end
            return table.concat(out, " ")
        end
        local original = nil
        pcall(function() original = ksl:GetConsoleVariableIntValue(CVAR) end)
        log("padsplit: before: " .. readCvar())
        local function setCvar(v, tag)
            local ok, err = pcall(function() ksl:ExecuteConsoleCommand(UEHelpers.GetWorld(), CVAR .. " " .. tostring(v), locals[1]) end)
            log("padsplit: set " .. CVAR .. " " .. tostring(v) .. " (" .. tag .. ") " .. (ok and "ok" or tostring(err)) .. "; now " .. readCvar())
        end
        local startClock = os.clock()
        created = UEHelpers.GetGameplayStatics():CreatePlayer(locals[1], 1, true)
        log("padsplit: created " .. name(created))
        local hostPawn = get(locals[1], "Pawn")
        local function place(tag)
            local guestPawn = get(created, "Pawn")
            if not valid(hostPawn) or not valid(guestPawn) then log("padsplit place " .. tag .. ": pawn missing") return end
            local loc = hostPawn:K2_GetActorLocation()
            local ok = guestPawn:K2_SetActorLocationAndRotation({ X = loc.X + 150.0, Y = loc.Y, Z = loc.Z + 20.0 }, hostPawn:K2_GetActorRotation(), false, {}, true)
            log("padsplit place " .. tag .. " result " .. tostring(ok))
        end
        place("+0")
        after(1500, function() place("+1.5s") end)
        local NATIVE = "ue4ss\\Mods\\HLSplitProbe\\native\\hlnative.dll"
        local function nativeCall(fnName)
            local fn, err = package.loadlib(NATIVE, fnName)
            if not fn then log("padsplit: loadlib " .. fnName .. " failed: " .. tostring(err)) return end
            local ok, e = pcall(fn)
            local last = "?"
            pcall(function()
                local f = io.open("ue4ss/Mods/HLSplitProbe/native_out.txt", "r")
                if f then for l in f:lines() do last = l end f:close() end
            end)
            log("padsplit: " .. fnName .. (ok and "" or (" error " .. tostring(e))) .. " -> " .. last)
        end
        after(3300, function()
            local f = io.open("ue4ss/Mods/HLSplitProbe/native_in.txt", "w")
            if f then f:write(string.format("%.0f\n", UEHelpers.GetGameViewportClient():GetAddress())) f:close() end
            nativeCall("hl_layout_enable")
        end)
        after(4000, function() setCvar(0, "own pad per player") end)
        -- v27: pad report alongside, so the log shows which pad was used when a wizard moved.
        -- v28: also what each player controller itself sees of the bottom face button and the
        -- left stick (APlayerController::IsInputKeyDown / GetInputAnalogKeyState), logged when
        -- it changes: shows whether player 2's input reaches the guest's controller at all.
        local function key(n) local k = nil pcall(function() k = { KeyName = FName(n) } end) return k end
        local KEY_A, KEY_LY = key("Gamepad_FaceButton_Bottom"), key("Gamepad_LeftY")
        local lastSeen = {}
        local function pcSeen(tag, pc)
            local down, ly = "?", "?"
            pcall(function() down = tostring(pc:IsInputKeyDown(KEY_A)) end)
            pcall(function() ly = string.format("%.1f", pc:GetInputAnalogKeyState(KEY_LY)) end)
            local s = "A=" .. down .. " LY=" .. ly
            if lastSeen[tag] ~= s then
                lastSeen[tag] = s
                log("padsplit seen " .. tag .. " " .. s .. " at +" .. string.format("%.1f", os.clock() - startClock) .. "s")
            end
        end
        for t = 4200, 54000, 200 do
            after(t, function()
                local fn = package.loadlib(NATIVE, "hl_pads_report")
                if fn then pcall(fn) end
                pcSeen("host", locals[1])
                pcSeen("guest", created)
            end)
        end
        -- v28: phase B from +24 s: give player 2's Slate user focus on the game viewport.
        after(24000, function()
            local wbl = nil
            pcall(function() wbl = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary") end)
            local ok1, e1 = pcall(function() wbl:SetInputMode_GameOnly(created) end)
            log("padsplit: PHASE B SetInputMode_GameOnly(guest) " .. (ok1 and "ok" or tostring(e1)))
            local ok2, e2 = pcall(function() wbl:SetFocusToGameViewport() end)
            log("padsplit: PHASE B SetFocusToGameViewport " .. (ok2 and "ok" or tostring(e2)))
        end)
        local lastHost, lastGuest = nil, nil
        for t = 5000, 54000, 2500 do
            after(t, function()
                local gp = get(created, "Pawn")
                local h, g = call(hostPawn, "K2_GetActorLocation"), call(gp, "K2_GetActorLocation")
                local function moved(a, b)
                    if not a or not b then return "?" end
                    local ok, d = pcall(function() return math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2) end)
                    return ok and string.format("%.0f", d) or "?"
                end
                log(string.format("padsplit track +%.1fs host %s moved %s | guest %s moved %s", t / 1000,
                    vec3(h), moved(h, lastHost), vec3(g), moved(g, lastGuest)))
                if h then lastHost = { X = h.X, Y = h.Y } end
                if g then lastGuest = { X = g.X, Y = g.Y } end
            end)
        end
        after(55000, function() setCvar(original or 1, "restore") end)
        after(56000, function() removeCreated() end)
        after(57500, function() nativeCall("hl_layout_disable") end)
        after(58500, function() log("padsplit: after: " .. readCvar()) log("PADSPLIT COMPLETE") padSplitRunning = false end)
    end)
end
RegisterKeyBind(Key.K, { ModifierKey.CONTROL }, runPadSplit)

-- v25: pad report (Ctrl+Alt+J), read-only. Every 200 ms for 45 s, on the game thread, the native
-- module writes what the game process sees of the pads (XInput slots, Steam Input controllers
-- and the XInput slot Steam gives each) to native_out.txt when it changes.
local PAD_DLL = "ue4ss\\Mods\\HLSplitProbe\\native\\hlnative.dll"
local padReportRunning = false
RegisterKeyBind(Key.J, { ModifierKey.CONTROL }, function()
    if padReportRunning then log("pads: already running; ignored") return end
    padReportRunning = true
    log("pads: report for 45 s")
    for t = 0, 45000, 200 do
        after(t, function()
            local fn, err = package.loadlib(PAD_DLL, "hl_pads_report")
            if fn then
                local ok, e = pcall(fn)
                if not ok then log("pads: error " .. tostring(e)) end
            elseif t == 0 then
                log("pads: loadlib failed: " .. tostring(err))
            end
        end)
    end
    after(45500, function() padReportRunning = false log("PADS REPORT COMPLETE") end)
end)

-- v29: join / leave keys for free testing (Ctrl+Alt+G joins the guest, Ctrl+Alt+L makes her leave).
-- Join runs the steps that worked in probe 32; leave undoes them in reverse. Both idempotent.
-- Owned changes: the guest player; the viewport layout slot (native module, restored on leave);
-- the console variable Slate.ForceRerouteAllInputToPlayerZero (value before join recorded and
-- written back on leave).
local session = { joined = false, cvarOriginal = nil, layout = false, busy = false, guestAddr = nil }
local SESSION_NATIVE = "ue4ss\\Mods\\HLSplitProbe\\native\\hlnative.dll"
local SHADER_NATIVE = "ue4ss\\Mods\\HLSplitProbe\\dlls\\main.dll"   -- the copy UE4SS starts with the game
-- the last line the native side wrote; only the end of the file is read (it grows, and reading all of it took 80 ms)
local function nativeLast()
    local last = "?"
    pcall(function()
        local f = io.open("ue4ss/Mods/HLSplitProbe/native_out.txt", "rb")
        if not f then return end
        f:seek("set", math.max(0, f:seek("end") - 6000))
        for l in f:read("a"):gmatch("[^\r\n]+") do last = l end
        f:close()
    end)
    return last
end
local function sessionNative(fnName, dll)
    local fn, err = package.loadlib(dll or SESSION_NATIVE, fnName)
    if not fn then log("session: loadlib " .. fnName .. " failed: " .. tostring(err)) return nil end
    local ok, e = pcall(fn)
    local last = nativeLast()
    log("session: " .. fnName .. (ok and "" or (" error " .. tostring(e))) .. " -> " .. last)
    if fnName:find("_on$") or fnName:find("_enable$") then session.refused = session.refused or {} session.refused[fnName] = not ok or last:find("refused", 1, true) ~= nil or nil end
    return last
end
local function sessionKsl() local o = nil pcall(function() o = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary") end) return o end
local function sessionWbl() local o = nil pcall(function() o = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary") end) return o end
local function cvarGet() local v = nil pcall(function() v = sessionKsl():GetConsoleVariableIntValue(CVAR) end) return v end
local function cvarSet(v, pc)
    local ok, err = pcall(function() sessionKsl():ExecuteConsoleCommand(UEHelpers.GetWorld(), CVAR .. " " .. tostring(v), pc) end)
    log("session: " .. CVAR .. " " .. tostring(v) .. " " .. (ok and "ok" or tostring(err)) .. ", now " .. tostring(cvarGet()))
end
-- v32: "the player" slot (ABiped_Player::TheBipedPlayer). Her BeginPlay takes it at join, and
-- removing her leaves it empty, which froze the host's movement after leave (probe 34).
-- Owner: this session. Precondition for every write: GetTheBipedPlayer() names the wizard we
-- expect, and the native module writes only if the raw slot holds an expected value.
-- Check after every write: GetTheBipedPlayer() must name the new holder, else the old value is
-- written back. The slot is located by value (exactly one hit in the main module's writable
-- sections), never by a stored offset.
local bipedCdoCache = nil
local function slotHolder()
    if not valid(bipedCdoCache) then
        pcall(function() bipedCdoCache = StaticFindObject("/Script/Phoenix.Default__Biped_Player") end)
    end
    local r = nil
    pcall(function() r = bipedCdoCache:GetTheBipedPlayer() end)
    return r
end
local function addrOf(o)
    if not valid(o) then return 0 end
    local ok, a = pcall(function() return o:GetAddress() end)
    if ok and type(a) == "number" then return a end
    return 0
end
local function nativeIn(...)
    local parts = {}
    for _, v in ipairs({ ... }) do parts[#parts + 1] = string.format("%.0f", v) end
    local f = io.open("ue4ss/Mods/HLSplitProbe/native_in.txt", "w")
    if f then f:write(table.concat(parts, " ") .. "\n") f:close() end
end
local function hostPawnNow()
    local hostPc = session.joined and session.hostPc or nil
    if not valid(hostPc) then
        pcall(function() hostPc = UEHelpers.GetGameplayStatics():GetPlayerController(UEHelpers.GetWorld(), 0) end)
    end
    -- v55: while the map is open the host's controller drives a map camera, not his wizard. Taken for him, it looked like a
    -- long trip, and she was brought to him each time; and leaving gave "the player" to that camera. The wizard he had is
    -- remembered until the next map load.
    local p = get(hostPc, "Pawn")
    local ok, is = pcall(function() return valid(p) and p:IsA(StaticFindObject("/Script/Phoenix.Biped_Player")) end)
    if ok and is then session.hostWiz = p end
    return valid(session.hostWiz) and session.hostWiz or p
end
-- v107: the same for hers. At an astronomy table her controller drives a camera; the mod took it for her wizard, and a wizard's
-- question put to a camera crashed the game.
function HL_HER()
    local p = get(created, "Pawn")
    if valid(p) and addrOf(p) ~= session.herWas then
        local ok, is = pcall(function() return p:IsA(StaticFindObject("/Script/Phoenix.Biped_Player")) end)
        if ok and is then session.herWiz, session.herWas, session.herOf = p, addrOf(p), addrOf(created) end
    end
    return valid(created) and session.herOf == addrOf(created) and valid(session.herWiz) and session.herWiz or p
end
local function slotWho(hostAddr, guestAddr)
    local a = addrOf(slotHolder())
    if a == 0 then return "none", a end
    if a == hostAddr then return "HOST", a end
    if guestAddr ~= 0 and a == guestAddr then return "guest", a end
    return "other", a
end
-- Give the slot to the host. expected: the raw values the slot may hold now (the guest's
-- address, or 0 after her removal).
local function slotToHost(tag, guestAddr)
    local hostAddr = addrOf(hostPawnNow())
    if hostAddr == 0 then log("slot " .. tag .. ": refused, no host wizard") return false end
    local who = slotWho(hostAddr, guestAddr)
    if who == "HOST" then log("slot " .. tag .. ": host already holds it") return true end
    if who == "other" then log("slot " .. tag .. ": refused, held by an unknown object") return false end
    if who == "guest" then
        nativeIn(guestAddr)
        sessionNative("hl_slot_find")
    end
    nativeIn(guestAddr, 0, hostAddr)
    local r = sessionNative("hl_slot_write") or ""
    if not r:find("slot write: ok", 1, true) then log("slot " .. tag .. ": not written") return false end
    local now = slotWho(hostAddr, guestAddr)
    if now == "HOST" then log("slot " .. tag .. ": PASS, GetTheBipedPlayer() is the host") return true end
    -- the getter disagrees: put back what was there (only if the slot still holds our value)
    nativeIn(hostAddr, hostAddr, who == "guest" and guestAddr or 0)
    sessionNative("hl_slot_write")
    log("slot " .. tag .. ": FAIL, GetTheBipedPlayer() reports " .. now .. " after the write; old value written back")
    return false
end
-- v34: tick scope (TICK_SCOPE_MAP.md). While one of her own updates runs (her pawn, her
-- controller, her camera manager, and anything whose owner chain leads to them), "the player"
-- slot holds her; otherwise the host. The native module replaces the update entry of the
-- engine's two tick-function tables and finds where actors and components keep their owner
-- from the pairs below (each read through the reflected GetOwner()).
local scopeFns = {}
local function scopeNative(fnName)   -- quiet call (no UE4SS log line); result goes to native_out.txt
    local fn = scopeFns[fnName]
    if not fn then
        fn = package.loadlib(SESSION_NATIVE, fnName)
        if not fn then return false end
        scopeFns[fnName] = fn
    end
    return pcall(fn)
end
local function ownerOf(o)
    local r = nil
    if valid(o) then pcall(function() r = o:GetOwner() end) end
    return r
end
-- v34c: the set is the wizard named by setPc ("guestPc" below); in the inverse mode (Ctrl+F6)
-- that is the host, and the other wizard supplies the second half of the owner pairs.
local function scopeInputFor(guestPc, hostPc)
    local guestPawn, hostPawn = get(guestPc, "Pawn"), get(hostPc, "Pawn")
    if not valid(guestPawn) or not valid(hostPawn) then return nil, "a wizard is missing" end
    local set = {}
    for _, o in ipairs({ guestPawn, guestPc, get(guestPc, "PlayerCameraManager") }) do
        local a = addrOf(o)
        if a ~= 0 then set[#set + 1] = string.format("%.0f", a) end
    end
    local comps = {}
    for _, pawn in ipairs({ guestPawn, hostPawn }) do
        for _, prop in ipairs({ "CharacterMovement", "Mesh", "CapsuleComponent" }) do
            local c = get(pawn, prop)
            local o = ownerOf(c)
            if valid(c) and valid(o) and addrOf(o) == addrOf(pawn) then
                comps[#comps + 1] = string.format("%.0f %.0f", addrOf(c), addrOf(o))
            end
        end
    end
    local actors = {}
    for _, pc in ipairs({ guestPc, hostPc }) do
        for _, a in ipairs({ get(pc, "Pawn"), get(pc, "PlayerCameraManager") }) do
            local o = ownerOf(a)
            if valid(a) and valid(o) then actors[#actors + 1] = string.format("%.0f %.0f", addrOf(a), addrOf(o)) end
        end
    end
    return string.format("%.0f %d %s %d %s %d %s\n", addrOf(guestPawn), #set, table.concat(set, " "),
        #comps, table.concat(comps, " "), #actors, table.concat(actors, " ")), #set .. " objects, " .. #comps
        .. " component pairs, " .. #actors .. " actor pairs"
end
-- The host is remembered while a guest is joined: with the player-lookup redirect on, "player 0"
-- answers with the guest whenever the slot holds her, and that includes calls made from here.
local function hostController()
    local hostPc = session.hostPc
    if session.joined and valid(hostPc) then return hostPc end
    pcall(function() hostPc = UEHelpers.GetGameplayStatics():GetPlayerController(UEHelpers.GetWorld(), 0) end)
    return hostPc
end
local function scopeInput(guestPc)
    if session.inverse then return scopeInputFor(hostController(), guestPc) end
    return scopeInputFor(guestPc, hostController())
end
local function writeNativeIn(text)
    local f = io.open("ue4ss/Mods/HLSplitProbe/native_in.txt", "w")
    if f then f:write(text) f:close() end
end
-- Which of her objects run the behavior trees (the wizard state machine: fall, jump, dodge...)?
local function scopeTreeCheck(guestPc)
    local guestPawn = get(guestPc, "Pawn")
    local n, hers, names = 0, 0, {}
    for _, c in ipairs(all("BTCustomComponent")) do
        n = n + 1
        local o = ownerOf(c)
        local a = addrOf(o)
        if a ~= 0 and (a == addrOf(guestPawn) or a == addrOf(guestPc)) then
            hers = hers + 1
            local function sname(x) local s = name(x) return s:match("([^%.:]+)$") or s end
            names[#names + 1] = sname(c) .. " on " .. sname(o)
        end
    end
    log("scope: behavior-tree components in the world " .. n .. ", owned by her pawn or controller " .. hers
        .. (hers > 0 and (": " .. table.concat(names, ", ")) or ""))
end
local function scopeRefresh()
    if not session.scope or not valid(created) then return end
    local text = scopeInput(created)
    if text then writeNativeIn(text) scopeNative("hl_scope_set") end
    after(2000, scopeRefresh)
end
local function scopeEnable()
    local text, what = scopeInput(created)
    if not text then log("scope: not enabled, " .. tostring(what)) return end
    writeNativeIn(text)
    log("scope: enabling with " .. what)
    local r = sessionNative("hl_scope_enable") or ""
    session.scope = r:find("scope enable: ok", 1, true) ~= nil
    if session.scope then
        pcall(function()      -- v53: what hangs on her or her broom is hers too
            local p = HL_HER()
            local c = get(p, "RootComponent")
            writeNativeIn(string.format("%.0f %.0f\n", HL.propAddr(p, "RootComponent") - addrOf(p), HL.propAddr(c, "AttachParent") - addrOf(c)))
            sessionNative("hl_attach_at")
        end)
        pcall(scopeTreeCheck, created)
        after(2000, scopeRefresh)
    else
        log("scope: NOT enabled (see the native line above); the host keeps the slot for everything")
    end
end
local function scopeDisable(tag)
    session.scope = false
    sessionNative("hl_scope_disable")
    log("scope: disabled (" .. tag .. ")")
end

-- v45: pad roles (native hl_pads_roles). The PlayStation pad is the host's, the other the
-- guest's, whatever slots they sit on: the native part answers the game's pad 0 with the host's
-- pad and pad 1 with the guest's. (Before v45 the players' controller ids were swapped, which
-- also gave the keyboard to the guest.) Before a join the game sends every pad to the host
-- (CVAR = 1), so solo play does not change, except that the guest pad's Start joins.
local PS_TYPES = { [5] = true, [12] = true, [13] = true }   -- Steam input types PS4, PS3, PS5
local nativeFns = {}
local function nativeQuiet(fnName)
    local fn = nativeFns[fnName]
    if not fn then
        fn = package.loadlib(SESSION_NATIVE, fnName)
        if not fn then return false end
        nativeFns[fnName] = fn
    end
    return pcall(fn)
end
local function steamPads()
    local last = nil
    pcall(function()
        local f = io.open("ue4ss/Mods/HLSplitProbe/native_out.txt", "r")
        if f then
            for l in f:lines() do if l:find("steam loaded:", 1, true) then last = l end end
            f:close()
        end
    end)
    local pads = {}
    if last then
        for t, s in last:gmatch("type (%d+) xinput%-slot (%-?%d+)") do pads[#pads + 1] = { type = tonumber(t), slot = tonumber(s) } end
    end
    return pads
end
local pads = { on = false, last = nil, fixed = nil, keys = nil, pick = nil }
function pads.shake(times)      -- v76: vibration follows the roles, and comes back after a controller was gone
    pcall(function()
        local a = FindFirstOf("AvaAudio")
        if not valid(a) then return end
        writeNativeIn(string.format("%.0f\n", addrOf(a)))
        local r = sessionNative("hl_shake_on") or ""
        if times > 1 and r:find("waiting", 1, true) then after(1500, function() pads.shake(times - 1) end) end
    end)
end
-- v77: together, everybody keeps the controller they started with. Steam may hand the places out anew when one goes away and
-- comes back; two different kinds are told apart by their kind.
function pads.follow()
    if not pads.pick then return end
    local kind = {}
    for _, p in ipairs(pads.steam or {}) do if p.slot >= 0 then kind[p.slot] = p.type end end
    local a, b, k = pads.pick[1], pads.pick[2], pads.kinds
    if not k then pads.kinds = { a and kind[a] or 0, b and kind[b] or 0 } return end
    if k[1] == k[2] then return end
    local function place(at, want)
        if at == nil or want == 0 or kind[at] == want then return at end
        for s = 0, 3 do if kind[s] == want then return s end end
        return at
    end
    local x, y = place(a, k[1]), place(b, k[2])
    if x ~= nil and x == y then return end          -- one of them is not back yet
    if x ~= a or y ~= b then
        pads.pick = { x, y }
        log("pads: the controllers changed places; player 1 has " .. tostring(x or "the keyboard") .. ", player 2 " .. tostring(y or "the keyboard"))
    end
end
local function padRoles(joined)
    if not pads.on then return end
    pcall(function()
        local hs, gs = -1, -1
        if pads.fixed then hs, gs = pads.fixed[1], pads.fixed[2]          -- tests only (HL.padRoles)
        else
            sessionNative("hl_pads_report")
            pads.steam = steamPads()
            for _, p in ipairs(pads.steam) do
                if p.slot >= 0 then
                    if PS_TYPES[p.type] and hs < 0 then hs = p.slot elseif gs < 0 then gs = p.slot end
                end
            end
            if hs < 0 then gs = -1 end          -- no PlayStation pad: the lowest slot is the host's
            if joined then pads.follow() end
            if pads.pick then hs, gs = pads.pick[1] or -1, pads.pick[2] or -1 end      -- v74: chosen in the menu
            if pads.keys == "host" then hs, gs = -2, gs >= 0 and gs or hs              -- the keyboard's owner needs no pad
            elseif pads.keys == "guest" then gs = -2 end
        end
        writeNativeIn(string.format("%d %d %d\n", hs, gs, joined and 1 or 0))
        sessionNative("hl_pads_roles")
    end)
    pads.shake(4)
end
-- v35: slot watch (native, debug registers) and a census of the ControlMapper input watchers.
-- Probe 36: her actions (and her walking) are bound once, to whoever is "the player" during
-- her setup a few seconds after spawn. The watch logs every code location that reads or
-- writes the slot in a window (watch_out.txt); the census shows which wizard or controller
-- owns each input watcher component, and what the watchers point at.
session.watchJoin = true   -- v35: every join watches the slot for 7 s
local function watchStart(tag)
    local r = sessionNative("hl_watch_start") or ""
    log("WATCH start (" .. tag .. "): " .. r)
    return r:find("watch: on", 1, true) ~= nil
end
local function watchStop(tag)
    local r = sessionNative("hl_watch_stop") or ""
    log("WATCH stop (" .. tag .. "): " .. r)
end
local censusProps = nil   -- object properties of the watcher class, discovered once
local function whoIs(o, known)
    if not valid(o) then return "none" end
    local a = addrOf(o)
    for tag, x in pairs(known) do if a ~= 0 and a == x then return tag end end
    local ow = ownerOf(o)
    if valid(ow) then
        local b = addrOf(ow)
        for tag, x in pairs(known) do if b ~= 0 and b == x then return "owned by " .. tag end end
    end
    local n = name(o)
    return n:match("([^%.:]+)$") or n
end
local function census(tag)
    local hostPc = hostController()
    local known = { hostPawn = addrOf(get(hostPc, "Pawn")), hostPc = addrOf(hostPc),
                    guestPawn = addrOf(HL_HER()), guestPc = addrOf(created) }
    local comps = {}
    for _, c in ipairs(all("InputWatcherComponent")) do
        local w = whoIs(ownerOf(c), known)
        comps[w] = (comps[w] or 0) + 1
    end
    local parts = {}
    for w, n in pairs(comps) do parts[#parts + 1] = w .. " " .. n end
    log("CENSUS " .. tag .. ": InputWatcherComponent owners: " .. (#parts > 0 and table.concat(parts, ", ") or "none"))
    local watchers = all("BaseWatcher")
    if censusProps == nil then
        censusProps = {}
        local cls = nil
        pcall(function() cls = StaticFindObject("/Script/ControlMapper.BaseWatcher") end)
        local names = {}
        pcall(function()
            cls:ForEachProperty(function(p)
                local pn, pc = "?", "?"
                pcall(function() pn = p:GetFName():ToString() end)
                pcall(function() pc = p:GetClass():GetFName():ToString() end)
                names[#names + 1] = pn .. ":" .. pc
                if pc == "ObjectProperty" or pc == "WeakObjectProperty" then censusProps[#censusProps + 1] = pn end
            end)
        end)
        log("CENSUS BaseWatcher properties: " .. table.concat(names, ", "))
    end
    for _, pn in ipairs(censusProps) do
        local groups = {}
        for _, w in ipairs(watchers) do
            local v = get(w, pn)
            local ok, g = pcall(whoIs, v, known)
            g = ok and g or "?"
            groups[g] = (groups[g] or 0) + 1
        end
        local gp = {}
        for g, n in pairs(groups) do gp[#gp + 1] = g .. " " .. n end
        log("CENSUS " .. tag .. ": " .. #watchers .. " watchers by " .. pn .. ": " .. table.concat(gp, ", "))
    end
end
-- v36: event scope and player picks (native hl_ev_*). Every Blueprint event on one of her
-- objects runs with her as "the player", every one on his objects with him, and "player 0"
-- means her while the slot holds her. Input: both wizards' pawn, controller and camera manager,
-- the host's movement component, and (object, outer) pairs read through GetOuter().
local function evEnable()
    local hpc, gpc = hostController(), created
    local hp, gp = get(hpc, "Pawn"), get(gpc, "Pawn")
    local ids = { gp, gpc, get(gpc, "PlayerCameraManager"), hp, hpc, get(hpc, "PlayerCameraManager"), get(hp, "CharacterMovement") }
    local line = {}
    for i = 1, 7 do line[i] = string.format("%.0f", addrOf(ids[i])) end
    local pairs_ = {}
    for _, pawn in ipairs({ gp, hp }) do
        for _, prop in ipairs({ "CharacterMovement", "Mesh", "CapsuleComponent" }) do
            local c, o = get(pawn, prop), nil
            pcall(function() o = c:GetOuter() end)
            if valid(c) and valid(o) then pairs_[#pairs_ + 1] = string.format("%.0f %.0f", addrOf(c), addrOf(o)) end
        end
    end
    writeNativeIn(table.concat(line, " ") .. "\n" .. #pairs_ .. " " .. table.concat(pairs_, " ") .. "\n")
    local r = sessionNative("hl_ev_enable") or ""
    session.ev = r:find("events: ok", 1, true) ~= nil
    log("events: " .. (session.ev and "scope on" or "NOT on, see the native line above"))
    return session.ev
end
-- v56: the zones that forbid jumping and dodging (common rooms and the like) hold one player only: the ban went to whoever
-- came in first and was lifted from whoever left first, so either wizard could lose jump and dodge for good. The module
-- keeps a mark for each player per zone (hl_zones_on). It needs the zone's class, which is loaded with the first such zone.
local zones = { ready = false, CLASS = "/Game/Gameplay/Blueprints/Triggers/BP_WalkSpeedVolume.BP_WalkSpeedVolume_C" }
function zones.on()          -- asked again by the keeper until it is on
    if zones.ready or zones.refused or not session.ev then return end
    local cls = HL_LOADED(zones.CLASS)
    if not valid(cls) then return end
    local hp, gp, off = get(hostController(), "Pawn"), HL_HER(), nil
    if not valid(hp) or not valid(gp) then return end
    cls:ForEachProperty(function(p) if p:GetFName():ToString() == "Overlapped" then off = p:GetOffset_Internal() end end)
    local ev, ids = "BndEvt__StaticMesh_K2Node_ComponentBoundEvent_0_Component%sOverlapSignature__DelegateSignature", {}
    for _, n in ipairs({ ev:format("Begin"), ev:format("End"), "ReceiveEndPlay" }) do
        if not valid(StaticFindObject(zones.CLASS .. ":" .. n)) then zones.refused = true log("zones: refused, the zone has no " .. n) return end
        ids[#ids + 1] = FName(n):GetComparisonIndex()
    end
    if not off then zones.refused = true log("zones: refused, the zone has no mark") return end
    -- a zone she took before this was on, while he is not in it, lets go of her
    for _, v in ipairs(all("BP_WalkSpeedVolume_C")) do
        if v.Overlapped == true and not v:IsOverlappingActor(hp) and v:IsOverlappingActor(gp) then v:PopSpeedMode(gp) log("zones: she was let go of " .. v:GetFName():ToString()) end
    end
    writeNativeIn(string.format("%d %d %d %d %d %.0f %d\n", ids[1], ids[2], ids[3], cls:GetFName():GetComparisonIndex(), off, addrOf(hp), hp:GetFName():GetComparisonIndex()))
    zones.ready = (sessionNative("hl_zones_on") or ""):find("zones: ok", 1, true) ~= nil
    zones.refused = not zones.ready
end
-- Her removal takes her out of every zone, after the module's part is off already: what the zones show then is the host's
-- mark, and it has to stay.
function zones.shown()
    local t = {}
    for _, v in ipairs(all("BP_WalkSpeedVolume_C")) do t[#t + 1] = { v, v.Overlapped } end
    return t
end
function zones.putBack(t)
    for _, z in ipairs(t) do if valid(z[1]) and z[1].Overlapped ~= z[2] then z[1].Overlapped = z[2] end end
end
-- v37: the game sends messages such as MovementModeChanged to every listener, and the wizards'
-- own handlers do not check who sent them, so one player's jump put the other in Fall. Every
-- handler of the wizards' state trees and pawn whose first parameter is "Caller" goes to the
-- module, which skips a message that the other wizard sent.
local function ownMessages()
    local t0, seen, list = os.clock(), {}, {}
    local function scan(cls)
        local k = addrOf(cls)
        if k == 0 or seen[k] then return end
        seen[k] = true
        pcall(function()
            cls:ForEachFunction(function(f)
                local first = nil
                f:ForEachProperty(function(p) if first == nil then first = p:GetFName():ToString() end end)
                -- the bag is one for both: its change is heard by both item displays (v107), else the other's number stayed
                if first == "Caller" and f:GetFName():ToString() ~= "PlayerInventoryChanged" then list[#list + 1] = string.format("%.0f", addrOf(f)) end
            end)
        end)
    end
    for _, b in ipairs({ "BTService_AvaAITree", "BTTask_AvaAITree" }) do
        for _, o in ipairs(all(b)) do pcall(function() scan(o:GetClass()) end) end
    end
    pcall(function()
        local c = HL_HER():GetClass()
        while valid(c) do scan(c) c = c:GetSuperStruct() end
    end)
    -- v46: and those of the HUD, so that each player's HUD hears only its own player
    for _, b in ipairs({ "UserWidget", "PhoenixHUD" }) do
        for _, o in ipairs(all(b)) do
            pcall(function()
                local c = o:GetClass()
                while valid(c) and not seen[addrOf(c)] do scan(c) c = c:GetSuperStruct() end
            end)
        end
    end
    writeNativeIn(#list .. "\n" .. table.concat(list, "\n") .. "\n")
    local r = sessionNative("hl_ev_own") or ""
    log(string.format("events: %d sender handler(s), %.3f s", #list, os.clock() - t0))
    return r:find("own messages: ok", 1, true) ~= nil
end
local function evDisable(tag)
    session.ev = false
    sessionNative("hl_ev_disable")
    log("events: scope off (" .. tag .. ")")
end
-- v36: what the game hands to the newest wizard, handed back to the host in the frame she joins
-- (found in the kit's ABiped_Player::BeginPlay and APhoenixPlayerController::BeginPlay):
--   1. HoldPlayerUntilColliding: pins "the player" at the saved position until the level has
--      loaded, with the curtain down. It moved the host back to his last save point.
--      Undo: PhoenixGameInstance:ClearPlayerHold().
--   2. The Hermes message "BipedPlayerCreated": the HUD's widgets rebind to the wizard it names.
--      Left on her, the HUD shows her values, pause dies when she leaves, and the next fast
--      travel crashes on a widget whose wizard is gone. Undo: send it again for the host.
--   3. A second UMGInputManager actor, which listens to the FIRST player's pad (so each menu
--      press of the host counts twice) and registers itself as the one the menus use.
--      Undo: destroy hers, register the host's.
local function menuManagers()
    local t = {}
    for _, m in ipairs(all("UMGInputManager")) do t[#t + 1] = m end
    return t
end
-- v38: the managers' single "the player" pointers. UIManager keeps the controller whose HUD the
-- pause menu hides, in a field that is not reflected; left on her, pause crashed while she had a
-- plain HUD and stayed dead after she left. The module compares the managers' memory from right
-- before to right after CreatePlayer and puts back every field that went from him to her.
local SNAP_CLASSES = { "UIManager", "GameInstance", "GameInstanceSubsystem", "WorldSubsystem", "GameViewportClient",
                       "UMGFocusManager", "GameModeBase", "GameStateBase", "PhoenixHUD", "CheatManager",
                       "MissionManager" }      -- v62: it shows the task of the mission on the last HUD made, hers
local snapOffsets = {}
local function snapManagers()
    local t0, list, seen, names = os.clock(), {}, {}, {}
    local function add(o)
        local a = addrOf(o)
        if a == 0 or seen[a] or #list >= 1000 then return end
        seen[a] = true
        local c = o:GetClass()
        local k = addrOf(c)
        if snapOffsets[k] == nil then
            local hi, s = 0x28, c
            while valid(s) do
                s:ForEachProperty(function(p) local v = p:GetOffset_Internal() if v > hi then hi = v end end)
                s = s:GetSuperStruct()
            end
            snapOffsets[k] = hi
        end
        list[#list + 1] = string.format("%.0f %d", a, snapOffsets[k])
        names[string.format("%.0f", a)] = o
    end
    for _, cls in ipairs(SNAP_CLASSES) do for _, o in ipairs(all(cls)) do pcall(add, o) end end
    -- every other object whose class calls itself a manager or a system
    pcall(function()
        for _, o in ipairs(all("Info")) do pcall(add, o) end
        for _, cls in ipairs({ "ActorComponent" }) do
            for _, o in ipairs(all(cls)) do
                if o:GetClass():GetFName():ToString():find("Manager", 1, true) then pcall(add, o) end
            end
        end
    end)
    -- v87: the parts of the HUDs last. There can be over a thousand of them, and the list ends there: MissionManager came
    -- after them and was left out (December 29), so the story's tasks went to her line.
    for _, o in ipairs(all("UserWidget")) do pcall(add, o) end
    session.snapNames = names
    writeNativeIn(#list .. "\n" .. table.concat(list, "\n") .. "\n")
    local r = sessionNative("hl_own_snap") or ""
    log(string.format("ownership: %d object(s) to compare, %.3f s", #list, os.clock() - t0))
    return r:find("snapshot of", 1, true) ~= nil
end
local function snapBack(hostPc, guestPc, more)
    local t = {}
    for _, p in ipairs({ { hostPc, guestPc }, { get(hostPc, "Pawn"), get(guestPc, "Pawn") },
                         { get(hostPc, "PlayerCameraManager"), get(guestPc, "PlayerCameraManager") } }) do
        if valid(p[1]) and valid(p[2]) then t[#t + 1] = string.format("%.0f %.0f", addrOf(p[1]), addrOf(p[2])) end
    end
    for _, p in ipairs(more or {}) do t[#t + 1] = p end
    writeNativeIn(#t .. "\n" .. table.concat(t, "\n") .. "\n")
    sessionNative("hl_own_back")
    local f = io.open("ue4ss/Mods/HLSplitProbe/own_out.txt", "r")
    if f then
        for l in f:lines() do
            local a, rest = l:match("^(%d+) (.*)$")
            log("ownership: back to the host: " .. name(session.snapNames[a or ""]) .. " +" .. tostring(rest))
        end
        f:close()
    end
    session.snapNames = nil
end
local function ownershipToHost(tag, hostManager)
    local hp = hostPawnNow()
    if not valid(hp) then log("ownership " .. tag .. ": no host wizard") return false end
    local r = {}
    -- v37: the hold sets the held pawn's GravityScale to 0 and the release restores it, but only on
    -- the pawn that is "the player" by then. Hers stayed 0: she hovered, and her jumps never ended.
    local gp = HL_HER()
    local gm, hm = get(gp, "CharacterMovement"), get(hp, "CharacterMovement")
    local function grav() return tostring(get(hm, "GravityScale")) .. "/" .. tostring(get(gm, "GravityScale")) end
    local before = grav()
    local ok, e = pcall(function() UEHelpers.GetGameInstance():ClearPlayerHold() end)
    local between = grav()
    if valid(gm) and get(gm, "GravityScale") == 0 and (get(hm, "GravityScale") or 0) > 0 then
        pcall(function() gm.GravityScale = get(hm, "GravityScale") end)
    end
    r[#r + 1] = "hold cleared " .. (ok and "ok" or tostring(e)) .. ", gravity host/guest " .. before .. " -> " .. between .. " -> " .. grav()
    ok, e = pcall(function()
        StaticFindObject("/Script/Hermes.Default__HermesBPLibrary"):HermesExecuteAllAActor("BipedPlayerCreated", hp, hp)
    end)
    r[#r + 1] = "HUD message " .. (ok and "ok" or tostring(e))
    local removed, kept = 0, hostManager
    for _, m in ipairs(menuManagers()) do
        if valid(hostManager) and addrOf(m) ~= addrOf(hostManager) then
            if pcall(function() m:K2_DestroyActor() end) then removed = removed + 1 end
        end
    end
    if valid(kept) then
        for _, f in ipairs(all("UMGFocusManager")) do pcall(function() f.UMGInputManager = kept end) end
    end
    r[#r + 1] = "menu managers removed " .. removed .. ", host's " .. (valid(kept) and "registered" or "MISSING")
    log("ownership " .. tag .. ": " .. table.concat(r, "; "))
    return true
end
local function guestFocus()
    local w = sessionWbl()
    local ok1 = pcall(function() w:SetInputMode_GameOnly(created) end)
    local ok2 = pcall(function() w:SetFocusToGameViewport() end)
    log("session: guest focus SetInputMode_GameOnly " .. tostring(ok1) .. ", SetFocusToGameViewport " .. tostring(ok2))
end

-- v40: room lighting in the split views (native hl_light_on, see hlnative.c). The game keeps one
-- list of light volumes for all views, draws the "inside a room" mask and the room light of the
-- lower view in the wrong place, and so leaves the guest's half dark or blue indoors. v41: it also
-- swaps the finished picture once per view instead of once, which left the host without lamps and
-- the guest far too bright. v42: the sun's shadow maps are set up for the first view only; a second
-- setup in the same frame spoils them and lets daylight through the walls in both halves.
-- v44: the reflections of the lower view used the upper view's light lists (white blocks), and its
-- post processing started from an older picture (grey checkered faces, effects missing).
-- Owner: this session. Precondition: the native module found every piece of code and switched all
-- its parts on; otherwise it is switched off again and the settings are not touched.
-- Rollback: the settings get the values read before, and only then, some frames later, the
-- native part goes off (the changed code must not be in use at that moment).
local light = { on = false, enabled = true, before = nil }
-- v44: the game's older room light (DoOldRendering 1) floods other halls with sky light by day, so it
-- is only the fallback. The usual one has a shader that leaves out the view's position; the native
-- part hands the graphics driver a corrected copy. The game makes these shaders before any script
-- runs, so UE4SS starts that part itself (dlls/main.dll). If none was corrected, the older pass is used.
-- v64: r.CullInteriorExterior hides trees and the like for a camera in a room, but goes by one camera only: with him
-- in a room, she stood outside without trees. Off while both play; it cost nothing measurable (Great Hall, Hogsmeade).
local LIGHT_CVARS = { { "r.InsideVolume.FastTile", 0 }, { "r.CullInteriorExterior", 0 } }
local LIGHT_CVARS_OLDER = { { "r.WLightProbes.DoOldRendering", 1 }, { "r.InsideVolume.FastTile", 0 }, { "r.CullInteriorExterior", 0 } }
local function lightSet(n, v)
    pcall(function() sessionKsl():ExecuteConsoleCommand(UEHelpers.GetWorld(), n .. " " .. tostring(v), hostController()) end)
end
local function lightGet(n)
    local v = nil
    pcall(function() v = sessionKsl():GetConsoleVariableIntValue(n) end)
    return v
end
-- v65: each half is drawn as a picture of its own (native hl_halves_on), as the game does for one player, so none of the
-- faults above can happen; the patches above are only the fallback. Everything the game sets once a frame for the place of
-- the camera (sun, sky, fog, brightness and colours, the glow of lamps) is run again for the other camera between the two
-- pictures: one of them can be in a dungeon and the other in the sun.
-- The two settings let both pictures share their buffers. Without them the buffers are made anew for every picture, and the
-- frame rate halves (31 -> 15); with them it is the same as with one picture of two views.
local LIGHT_CVARS_HALVES = { { "r.SceneRenderTargetResizeMethodForceOverride", 1 }, { "r.SceneRenderTargetResizeMethod", 2 } }
light.halves = true                                             -- HL.halves(false) uses the older way
local function halvesOn(tag)
    local before, now = light.before or {}, {}                 -- still kept when she comes back right after a load
    for _, c in ipairs(LIGHT_CVARS_HALVES) do
        if before[c[1]] == nil then before[c[1]] = lightGet(c[1]) end
        lightSet(c[1], c[2])
        now[#now + 1] = c[1] .. " " .. tostring(before[c[1]]) .. " -> " .. tostring(lightGet(c[1]))
    end
    -- the object with those steps and the one with their numbers; menus and maps have their own, so those of this world
    local where = UEHelpers.GetWorld():GetFullName():match(" (.+)$")
    local function here(kind)
        for _, s in ipairs(FindAllOf(kind) or {}) do
            if valid(s) and s:GetFullName():find(where .. ":", 1, true) then return s end
        end
    end
    local steps, env = here("TickSequencerSingleton"), here("EnvironmentalGlobalsSingleton")
    local his, hers = get(hostController(), "Player"), get(created, "Player")
    local r = ""
    if steps and env and valid(his) and valid(hers) then
        nativeIn(3, addrOf(steps), addrOf(his), addrOf(hers), addrOf(env))
        r = sessionNative("hl_halves_on") or ""
    end
    if not (r:find("halves: on", 1, true) and r:find("light sets on", 1, true)) then
        sessionNative("hl_halves_off")
        for _, c in ipairs(LIGHT_CVARS_HALVES) do if before[c[1]] ~= nil then lightSet(c[1], before[c[1]]) end end
        light.before = nil
        log("light: a picture for each half refused (" .. tag .. "), the older way is used")
        return false
    end
    light.on, light.cvars, light.before = true, LIGHT_CVARS_HALVES, before
    log("light: on (" .. tag .. ", a picture for each half): " .. table.concat(now, ", "))
    return true
end
-- v111: before the split, not two seconds after it. Until then the game drew both halves in one picture for that long, and
-- with ray tracing on it crashed there (January 1, 2027, on this PC too: its list of things rays can hit had 735 entries and
-- entry 796 was filled in, RHI thread, +3F6E2EC). If the two pictures are refused, both halves stay in one picture: then ray
-- tracing is off while both play. Owner: this session. Rollback: light.rays(true), when she leaves or a map loads.
-- The three settings the game's own menu has are switched one by one. The one switch for all of them
-- (r.RayTracing.ForceAllRayTracingEffects 0) is no good: the game's light turns glaring, with black shadows (seen January 1).
light.RAYS = { "r.RayTracing.Shadows", "r.RayTracing.AmbientOcclusion", "r.RayTracing.Reflections" }
function light.rays(on)
    if on then
        if light.raysBefore == nil then return end
        for n, v in pairs(light.raysBefore) do lightSet(n, v) end
        light.raysBefore = nil
        log("light: ray tracing as before")
    elseif light.raysBefore == nil then
        light.raysBefore = {}
        local was = {}
        for _, n in ipairs(light.RAYS) do
            local v = lightGet(n)
            if v and v ~= 0 then light.raysBefore[n] = v was[#was + 1] = n:match("[^.]+$") lightSet(n, 0) end
        end
        if #was > 0 then log("light: no ray tracing while both play (" .. (light.safe() and "safe graphics" or "both halves are one picture") .. "; was on: " .. table.concat(was, ", ") .. ")") end
    end
end
-- v111: other computers. The mod is played with cards and settings that were never tried here.
--  1. Every join writes into the log what computer this is, the graphics settings, the frames a second alone and with two,
--     and the native parts that were refused: what is needed to help somebody from afar. It stays in the log on this computer.
--  2. A note on the disk says that a join is going on. If the game is gone before the join has held for 15 s, the next start
--     finds the note: from then on "safe graphics" is on, which is no ray tracing and no frame generation while both play.
--     The menu switches it. Owner: this session. Rollback: light.rays(true) and light.frames(true) when she leaves.
local pc = { NOTE = "ue4ss/Mods/HLSplitProbe/joining.txt", safe = false }
function light.safe() return pc.safe end
function pc.meter()                                              -- a function that tells the frames a second since its last call
    local n0, t0
    return function()
        local n, t = nil, os.clock()
        pcall(function() n = sessionKsl():GetFrameCount() end)
        local f = n and n0 and t - t0 > 0.5 and (n - n0) / (t - t0) or nil
        n0, t0 = n, t
        return f
    end
end
function pc.note(on)
    if on then
        local f = io.open(pc.NOTE, "w")
        if f then f:write("a join is going on\n") f:close() end
        pc.noted = true
    elseif pc.noted then
        os.remove(pc.NOTE)
        pc.noted = false
    end
end
function pc.start()                                              -- once, when the mod is loaded; true: the last join ended the game
    local f = io.open(pc.NOTE, "r")
    if f then f:close() os.remove(pc.NOTE) pc.safe = true log("pc: the game ended during the last join; safe graphics from now on (the menu has it)") end
    local tell = pc.meter()
    local function tick() local v = tell() if not session.joined then pc.alone = v end after(5000, tick) end
    after(5000, tick)
    return f ~= nil
end
function pc.tell()                                               -- at a join
    sessionNative("hl_pc")
    pcall(function()
        local s = FindFirstOf("PhoenixGameSettings")
        if not valid(s) then return end
        local function v(k) local x = get(s, k) return type(x) == "boolean" and (x and "yes" or "no") or tostring(x) end
        log(string.format("pc: ray tracing shadows %s, reflections %s, AO %s; upscaler %s; frame generation %s; low latency %s; anti-aliasing %s; window %sx%s; frames limit %s; safe graphics %s",
            v("bEnableRaytracingShadows"), v("bEnableRaytracingReflections"), v("bEnableRaytracingAO"), v("UpscaleMode"), tostring(get(get(s, "FrameGeneration"), "Mode")),
            v("LatencyMode"), v("AntiAliasingMode"), v("ResolutionSizeX"), v("ResolutionSizeY"), v("FrameRateLimit"), pc.safe and "on" or "off"))
    end)
end
function pc.held(id)                                             -- the join is complete
    local bad = {}
    for k in pairs(session.refused or {}) do bad[#bad + 1] = k end
    table.sort(bad)
    log("pc: native parts refused: " .. (#bad > 0 and table.concat(bad, ", ") or "none"))
    local alone, tell = pc.alone, pc.meter()
    local function whole(f) return f and string.format("%.0f", f) or "?" end
    tell()
    after(15000, function()
        if pc.id ~= id or not session.joined then return end
        pc.note(false)
        log("pc: " .. whole(alone) .. " frames a second alone, " .. whole(tell()) .. " with two (first 15 s)")
    end)
    after(75000, function() if pc.id == id and session.joined then log("pc: " .. whole(tell()) .. " frames a second with two (the minute after)") end end)
end
-- frame generation makes pictures between two of the game's; whether it copes with two pictures in each is not known. NVIDIA's
-- is asked with its own library (the settings menu keeps working), AMD's is a setting.
function light.frames(on)
    local lib = StaticFindObject("/Script/StreamlineDLSSGBlueprint.Default__StreamlineLibraryDLSSG")
    local n = "r.FidelityFX.FI.Enabled"
    if on then
        if light.genBefore and valid(lib) then pcall(function() lib:SetDLSSGMode(light.genBefore) end) log("light: NVIDIA frame generation as before (" .. tostring(light.genBefore) .. ")") end
        if light.fiBefore then lightSet(n, light.fiBefore) log("light: AMD frame generation as before") end
        light.genBefore, light.fiBefore = nil, nil
        return
    end
    if light.genBefore == nil and valid(lib) then
        local ok, mode = pcall(function() return lib:IsDLSSGSupported() and lib:GetDLSSGMode() or 0 end)
        if ok and type(mode) == "number" and mode ~= 0 then
            light.genBefore = mode
            pcall(function() lib:SetDLSSGMode(0) end)
            log("light: NVIDIA frame generation off while both play (was " .. mode .. ")")
        end
    end
    if light.fiBefore == nil and (lightGet(n) or 0) ~= 0 then
        light.fiBefore = lightGet(n)
        lightSet(n, 0)
        log("light: AMD frame generation off while both play")
    end
end
function pc.apply() if pc.safe then light.rays(false) light.frames(false) else if light.on then light.rays(true) end light.frames(true) end end
function light.early(tag)
    if light.on then return end
    if pc.safe then pc.apply() end
    if light.enabled and light.halves and (not light.before or light.cvars == LIGHT_CVARS_HALVES) and halvesOn(tag) then return end
    light.rays(false)
end
local function lightOn(tag)
    if light.on or not light.enabled then return end
    if light.halves and (not light.before or light.cvars == LIGHT_CVARS_HALVES) and halvesOn(tag) then return end
    local sh = sessionNative("hl_shader_status", SHADER_NATIVE) or ""
    local fixed = sh:find("shader: on", 1, true) ~= nil and (tonumber(sh:match("corrected (%d+)")) or 0) > 0
    if not light.before then light.cvars = fixed and LIGHT_CVARS or LIGHT_CVARS_OLDER end
    nativeIn(511)
    local r = sessionNative("hl_light_on") or ""
    if not (r:find("lists on", 1, true) and r:find("mask on", 1, true) and r:find("clear on", 1, true) and r:find("order on", 1, true)
            and r:find("sun on", 1, true) and r:find("room on", 1, true) and r:find("after on", 1, true) and r:find("post on", 1, true)
            and r:find("once on", 1, true)) then
        sessionNative("hl_light_off")
        log("light: not switched on (" .. tag .. ")")
        return
    end
    light.on = true
    if not light.before then
        light.before = {}
        for _, c in ipairs(light.cvars) do light.before[c[1]] = lightGet(c[1]) end
    end
    local now = {}
    for _, c in ipairs(light.cvars) do
        lightSet(c[1], c[2])
        now[#now + 1] = c[1] .. " " .. tostring(light.before[c[1]]) .. " -> " .. tostring(lightGet(c[1]))
    end
    log("light: on (" .. tag .. ", room light " .. (light.cvars == LIGHT_CVARS and "corrected" or "by the older pass") .. "): " .. table.concat(now, ", "))
end
local function lightOff(tag)
    light.rays(true)
    light.frames(true)
    pc.note(false)
    if not light.on then return end
    light.on = false
    if light.cvars == LIGHT_CVARS_HALVES then sessionNative("hl_halves_off") end    -- first, so no picture is drawn without the settings
    for _, c in ipairs(light.cvars) do
        if light.before and light.before[c[1]] ~= nil then lightSet(c[1], light.before[c[1]]) end
    end
    local now = {}
    for _, c in ipairs(light.cvars) do now[#now + 1] = c[1] .. " " .. tostring(lightGet(c[1])) end
    log("light: settings back (" .. tag .. "): " .. table.concat(now, ", "))
    -- two steps, so that after a map load some frames are drawn before the code changes
    after(300, function() after(300, function()
        if light.on then return end   -- a new join uses it again
        local halves = light.cvars == LIGHT_CVARS_HALVES
        light.before = nil
        if not halves then sessionNative("hl_light_off") end
    end) end)
end

-- v46: a HUD for each player. She gets the game's own HUD (PhoenixHud), made for her controller, and
-- the module runs it with her as "the player" (hl_hud_enable). Each player's HUD widgets are kept to
-- that player's half with viewport anchors. Making hers moves some managers' pointers to it (the HUD
-- the pause menu hides, the minimap...); those go back to the host's, as after CreatePlayer.
-- At leave: her HUD actor and widgets removed, the host's back on the whole screen.
local hud = { on = false, enabled = true, ROOTS = { "HUDWidgetRef", "Subtitle_HUD", "AudioHUD" } }
function hud.roots(pc)
    local h, t = get(pc, "MyHUD"), {}
    for _, n in ipairs(hud.ROOTS) do local w = get(h, n) if valid(w) then t[#t + 1] = w end end
    return t
end
function hud.place(pc, top, bottom)
    local n = 0
    for _, w in ipairs(hud.roots(pc)) do
        if pcall(function() w:SetAnchorsInViewport({ Minimum = { X = 0, Y = top }, Maximum = { X = 1, Y = bottom } }) end) then n = n + 1 end
    end
    local ok, e = pcall(hud.fit, get(get(pc, "MyHUD"), "HUDWidgetRef"), bottom - top < 0.75)
    if not ok then log("fit: ERROR " .. tostring(e)) end
    return n
end
-- v88: two parts of the HUD do not fit a half. "Mission completed" is 350 high and ends above the middle of the window: in a
-- half its upper part was cut off, and player 2's reached into the host's half. The experience badge covered the text of a new
-- mission, which a whole window has further down. Both get smaller and another place; the game's own come back with the whole
-- window. x, y: the place in the HUD; s: the size; px, py: the point that stays when it shrinks.
hud.FIT = { { "UI_BP_MissionBanner_New", "InvalidationBox_MissionCompleteBanner", x = 0, y = -82, s = 0.52, px = 0.5, py = 1 },
    { "XpMeter", x = 490, y = 20, s = 0.8, px = 0, py = 0 } }
hud.fits = {}
function hud.fit(w, half)
    for i, f in ipairs(hud.FIT) do
        local p = w
        for _, k in ipairs(f) do p = get(p, k) end
        local s = valid(p) and get(p, "Slot") or nil
        if valid(s) then
            local a = addrOf(p)
            local was = hud.fits[a]
            if was and was.n ~= name(p) then was = nil end      -- another one in its place
            if half then
                if not was then
                    local o, v = s:GetPosition(), p.RenderTransformPivot
                    hud.fits[a] = { n = name(p), x = o.X, y = o.Y, px = v.X, py = v.Y }
                end
                s:SetPosition({ X = f.x, Y = f.y })
                p:SetRenderTransformPivot({ X = f.px, Y = f.py })
                p:SetRenderScale({ X = f.s, Y = f.s })
            elseif was then
                hud.fits[a] = nil
                s:SetPosition({ X = was.x, Y = was.y })
                p:SetRenderTransformPivot({ X = was.px, Y = was.py })
                p:SetRenderScale({ X = 1, Y = 1 })
            end
        end
    end
end
-- Her own spells (v47). The equipped spells live in one manager object; the module gives her a second one and
-- switches between them together with "the player". See hl_spells_on.
local spells = { on = false, wait = {}, FILE = "ue4ss/Mods/HLSplitProbe/guest_spells.txt", GEAR = "ue4ss/Mods/HLSplitProbe/guest_gear.txt", SETS = 4, SLOTS = 4 }
-- Her choices are kept per character in a file of the mod's own, never in the save. One line each:
-- "<character> <set>:<slot>:<kind>:<name> ...", kind 0 = spell, 1 = tool. Which set was active is not kept: a new HUD
-- always shows the first one, so she always starts on it.
-- v84: <character> is the number the game gives each character when it is made (CharacterUID, kept in its saves). Two
-- characters can have one name, and before this they shared her things. Without the number the name still does.
function spells.uid()         -- asked of the game; the save list objects in memory are copies, and an old one stays around
    local d, u = FindFirstOf("PersistentData"), nil
    if valid(d) then pcall(function() u = d:GetCurrentPlayableCharacter().CharacterUID:ToString() end) end
    return u and #u == 32 and u:match("^%x+$") or nil
end
function spells.name()
    local ui, n = FindFirstOf("UIManager"), nil
    pcall(function() n = ui:GetPlayerName():ToString() end)
    return n and n ~= "" and (n:gsub("%s+", "_")) or nil
end
function spells.character()
    local id, n = spells.uid(), spells.name()
    if id and n then spells.adopt(id, n) end
    return id or n, n
end
-- What an older version kept under the name goes to the character it belongs to: the one whose collection has a piece
-- she wore (a piece that was found has a number of its own; what every character starts with has not, and says nothing).
-- With nothing to go by, to the first one that comes. Both files together.
function spells.adopt(id, n)
    local ok, e = pcall(function()
        local g, s = spells.lines(spells.GEAR), spells.lines()
        if not g[n] and not s[n] then return end
        if g[id] or s[id] then return end
        local worn, own = 0, 0
        for a, v in (g[n] or ""):gmatch("g:%u+:([%w_]+):(%x+)%f[%s%z]") do
            if #v == 32 then
                worn = worn + 1
                own = own + #spells.query("SELECT GearID FROM main.GearItemsDynamic WHERE GearID = '" .. a .. "' AND GearVariation = '" .. v .. "'")
            end
        end
        if worn > 0 and own == 0 then log("kept things of " .. n .. ": they belong to another character of that name") return end
        g[id], g[n] = g[n], nil
        s[id], s[n] = s[n], nil
        spells.write(spells.GEAR, g)
        spells.write(spells.FILE, s)
        log("kept things of " .. n .. ": now under this character's own number (" .. own .. " of " .. worn .. " pieces are here)")
    end)
    if not ok then log("kept things: ERROR " .. tostring(e)) end
end
function spells.read(m)
    local t = {}
    for g = 0, spells.SETS - 1 do
        for i = 0, spells.SLOTS - 1 do
            local v = {}
            m:GetItemName(g, i, 0, v)
            t[g .. ":" .. i] = { kind = m:GetItemType(g, i, 0), name = v.ItemName:ToString() }
        end
    end
    return t
end
function spells.lines(file)
    local all, f = {}, io.open(file or spells.FILE, "r")
    if f then
        for l in f:lines() do local k, rest = l:match("^(%S+) (.+)$") if k then all[k] = rest end end
        f:close()
    end
    return all
end
function spells.write(file, all)
    local f = assert(io.open(file, "w"))
    for k, l in pairs(all) do f:write(k, " ", l, "\n") end
    f:close()
end
function spells.keep()
    if not spells.on or not spells.key or not valid(spells.hers) then return end
    local ok, e = pcall(function()
        local t = spells.read(spells.hers)
        local o = {}
        for g = 0, spells.SETS - 1 do
            for i = 0, spells.SLOTS - 1 do
                local v = spells.later("spell", g .. ":" .. i, t[g .. ":" .. i])
                if v.kind == 0 or v.kind == 1 then o[#o + 1] = g .. ":" .. i .. ":" .. v.kind .. ":" .. v.name end
            end
        end
        local item = spells.itemLater(spells.hers:GetQuickWheelItem():ToString())
        if item then o[#o + 1] = "item:" .. item end
        local text = table.concat(o, " ")
        local all = spells.lines()
        if all[spells.key] == text then return end
        all[spells.key] = text
        spells.write(spells.FILE, all)
        log("spells: her choices kept for " .. (spells.who or spells.key))
    end)
    if not ok then log("spells: her choices were not kept: " .. tostring(e)) end
end
-- v84: an earlier save may not have a spell, tool or piece of clothing she chose later. She has the host's there, and her
-- choice stays in the file until she picks something else for that place: with the later save it is back.
function spells.later(what, at, v)
    local w = spells.wait[what .. at]
    if not w then return v end
    if v.name == w.now then return w end
    spells.wait[what .. at] = nil
    return v
end
function spells.owned(item) return #spells.query("SELECT ItemID FROM main.InventoryDynamic WHERE CharacterID = 'Player0' AND ItemID = '" .. item .. "' AND Count > 0") > 0 end
function spells.restore()
    local kept, m = spells.key and spells.lines()[spells.key], spells.hers
    for k in pairs(spells.wait) do if k:find("^spell") then spells.wait[k] = nil end end
    if m:GetActiveGroupIndex() ~= 0 then m:SetCurrentGroupIndex(0) end
    if not kept then return end
    local now = spells.read(m)
    local locks = StaticFindObject("/Script/Phoenix.LockManagerInterface"):GetCDO()
    local put, not_learned = 0, 0
    for g, i, kind, n in kept:gmatch("(%d):(%d):(%d):(%S+)") do
        local at = now[g .. ":" .. i]
        if at and at.name ~= n then
            local have
            if kind == "0" then have = locks:IsUnlockedPure(FName("Spell_" .. n)) else have = spells.owned(n) end
            if not have then
                not_learned = not_learned + 1
                spells.wait["spell" .. g .. ":" .. i] = { kind = tonumber(kind), name = n, now = at.name }
            elseif kind == "0" then
                m:SlotSpellFromCode(n, tonumber(i), tonumber(g))
                put = put + 1
            else
                m:SetCurrentGroupIndex(tonumber(g))
                m:SlotToolFromCode(n, tonumber(i))
                put = put + 1
            end
        end
    end
    if m:GetActiveGroupIndex() ~= 0 then m:SetCurrentGroupIndex(0) end
    log("spells: her choices for " .. (spells.who or spells.key) .. ": " .. put .. " put back" .. (not_learned > 0 and ", " .. not_learned .. " not in this save, kept for later" or ""))
end
-- v87: early in the story there is no spell menu, and the story puts a new spell into the host's set itself (Lumos in the first
-- trial). What comes into his set that way comes into hers too: into the same place if that is free, else into the next free
-- one, never over a choice of hers. What he picks in his own menu stays his. With nothing in her set she gets all of his.
function spells.free(v) return v.name == "" or v.name == "None" end
function spells.story()
    local h = spells.on and valid(spells.hers) and spells.host() or nil
    if not h or addrOf(h) == addrOf(spells.hers) then return end
    local his = spells.read(h)
    local was = spells.seen
    if StaticFindObject("/Script/ControlMapper.Default__ContextFilterComponent"):GetContextOnActor(hostPawnNow(), { ContextName = FName("ActionMode_InSelection") }) then spells.picks = true return end      -- his menu: what is new after it is his own choice
    local mine = spells.read(spells.hers)
    local none, has = true, {}
    for _, v in pairs(mine) do if not spells.free(v) then none = false has[v.name] = true end end
    local old = {}
    for _, v in pairs(was or {}) do old[v.name] = true end
    spells.seen = his
    local chosen = spells.picks
    spells.picks = nil
    if not none and (not was or chosen) then return end
    for g = 0, spells.SETS - 1 do
        for i = 0, spells.SLOTS - 1 do
            local v = his[g .. ":" .. i]
            if v.kind == 0 and not spells.free(v) and not has[v.name] and (none or not old[v.name]) then
                local at = spells.free(mine[g .. ":" .. i]) and i or nil
                for k = 0, spells.SLOTS - 1 do if not at and spells.free(mine[g .. ":" .. k]) then at = k end end
                if at then
                    spells.hers:SlotSpellFromCode(v.name, at, g)
                    mine[g .. ":" .. at], has[v.name] = v, true
                    log("spells: " .. v.name .. " from the story, also in her set (" .. g .. ":" .. at .. ")")
                end
            end
        end
    end
end
-- v106: the item of her wheel (potion or plant). Hers was kept from an earlier visit while her new HUD showed the host's:
-- she saw one thing and used another. Now both are set when she joins: to her last choice, kept in the file with her
-- spells, else to the host's. An item this save has not unlocked waits like a spell does.
function spells.itemLater(n)
    local w = spells.waitItem
    if w and n == w.now then return w.name end
    spells.waitItem = nil
    return n ~= "None" and n ~= "" and n or nil
end
function spells.item()
    local h = spells.on and valid(spells.hers) and spells.host() or nil
    if not h or addrOf(h) == addrOf(spells.hers) then return end
    local his, hers = h:GetQuickWheelItem():ToString(), spells.hers:GetQuickWheelItem():ToString()
    local kept = ((spells.key and spells.lines()[spells.key]) or ""):match("item:([%w_]+)")
    local n = kept or his
    spells.waitItem = nil
    if kept then
        local locks = StaticFindObject("/Script/Phoenix.LockManagerInterface"):GetCDO()
        local plant = kept:match("^(.+)_Byproduct$")
        if not (locks:IsUnlockedPure(FName("SancWheel_" .. kept)) or locks:IsUnlockedPure(FName(plant and "Plant_" .. plant or "Potion_" .. kept))) then
            n = his
            spells.waitItem = { name = kept, now = his }
        end
    end
    local w, set = get(get(get(created, "MyHUD"), "HUDWidgetRef"), "UI_BP_QuickItemHUD"), StaticFindObject("/Script/Phoenix.QuickActionManager:SetQuickWheelItem")
    if n == "" or n == "None" or not valid(w) or not valid(set) then log("item: nothing to choose (" .. tostring(n) .. ")") return end
    local show, f = StaticFindObject("/Game/UI/HUD/QuickAction/UI_BP_QuickItemHUD.UI_BP_QuickItemHUD_C:SetItem"), FName(n)
    if not valid(show) then log("item: her display was not found") return end
    writeNativeIn(string.format("%.0f %.0f %.0f %.0f %d\n", addrOf(spells.hers), addrOf(set), addrOf(w), addrOf(show), f:GetComparisonIndex()))
    sessionNative("hl_item_put")
    log("item: hers is " .. spells.hers:GetQuickWheelItem():ToString() .. " (" .. (spells.waitItem and "his, " .. kept .. " is not in this save" or kept and "her last choice" or "his") .. "), it was " .. hers .. ", his is " .. his)
end
function spells.host()       -- the game's own answer; asked from outside her code it is the host's
    local m = StaticFindObject("/Script/Phoenix.Default__QuickActionManager"):Get()
    return valid(m) and m or nil
end
function spells.join()
    spells.on, spells.hers = false, nil
    local h = spells.host()
    if not h then log("spells: shared with the host, his manager was not found") return end
    local ids = {}
    for _, n in ipairs({ "OnAboutToSaveGame", "OnSaveGameLoaded" }) do
        local a = addrOf(StaticFindObject("/Script/Phoenix.QuickActionManager:" .. n))
        if a ~= 0 then ids[#ids + 1] = string.format("%.0f", a) end
    end
    writeNativeIn(string.format("%.0f %d %s\n", addrOf(h), #ids, table.concat(ids, " ")))
    local r = sessionNative("hl_spells_on") or ""
    local at = tonumber(r:match("spells: ok, hers (%d+)") or "")
    if not at then log("spells: shared with the host, see the native line above") return end
    for _, m in ipairs(FindAllOf("QuickActionManager") or {}) do if addrOf(m) == at then spells.hers = m end end
    spells.on, spells.seen, spells.picks = spells.hers ~= nil, nil, nil
    log("spells: she has her own" .. (spells.on and "" or ", but the script did not find them"))
    if spells.on then
        spells.key, spells.who = spells.character()
        local ok, e = pcall(function() spells.hers:InitializeLoadouts() spells.restore() end)      -- the host's, then her own choices
        if not ok then log("spells: ERROR " .. tostring(e)) end
    end
    -- her spell menu: she is the menu's player while it is open (hl_menu_open)
    local ws = get(get(UEHelpers.GetWorld(), "PersistentLevel"), "WorldSettings")
    local at = valid(ws) and HL.propAddr(ws, "PauserPlayerState")
    if at then writeNativeIn(string.format("%.0f\n", at)) sessionNative("hl_menu_pause") end
    if not spells.hooked then
        spells.opens = package.loadlib(SESSION_NATIVE, "hl_menu_open")
        local ok, e = pcall(RegisterHook, "/Script/Phoenix.UIBlueprintFunctionLibrary:AsyncLoadActionSelectionUI", function()
            local hers = spells.on and spells.opens and select("#", spells.opens(1)) > 0
            hud.spellOpens(hers and 1 or 2)
        end)
        spells.hooked = ok
        if not ok then log("spells: her menu stays the host's: " .. tostring(e)) end
    end
end
-- Menu buttons (v48): the game has one input manager for its menus, on the first controller. She gets a second one on
-- hers, made by the game's own spawn functions, and the module points the menus at it while her code runs.
function spells.inputs()
    local fm = FindFirstOf("UMGFocusManager")
    local his, pc = valid(fm) and get(fm, "UMGInputManager"), created
    if not valid(his) or not valid(pc) then log("inputs: the game's menu input manager was not found; her wheels stay without buttons") return end
    local gs, hers = UEHelpers.GetGameplayStatics(), nil
    local T = { Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Translation = { X = 0, Y = 0, Z = 0 }, Scale3D = { X = 1, Y = 1, Z = 1 } }
    local ok, e = pcall(function()
        hers = gs:BeginDeferredActorSpawnFromClass(pc, his:GetClass(), T, 1, pc)
        hers.AutoReceiveInput = 0
        gs:FinishSpawningActor(hers, T)
        hers.InputPriority = his.InputPriority
        hers:EnableInput(pc)
    end)
    spells.input = hers
    local at = ok and HL.propAddr(fm, "UMGInputManager")
    if not at then log("inputs: ERROR " .. tostring(e)) spells.inputsOff() return end
    writeNativeIn(string.format("%.0f %.0f %.0f\n", at, his:GetAddress(), hers:GetAddress()))
    local r = sessionNative("hl_inputs_on") or ""
    if not r:find("inputs: ok", 1, true) then pcall(function() fm.UMGInputManager = his end) spells.inputsOff() end
end
function spells.inputsOff()
    local hers = spells.input
    spells.input = nil
    if not valid(hers) then return end
    pcall(function() if valid(created) then hers:DisableInput(created) end end)
    pcall(function() hers:K2_DestroyActor() end)
end
function spells.menuOpen()
    local ok, r = pcall(function()
        local gp = HL_HER()
        return session.joined and spells.on and valid(gp) and UEHelpers.GetGameplayStatics():IsGamePaused(UEHelpers.GetWorld())
            and StaticFindObject("/Script/ControlMapper.Default__ContextFilterComponent"):GetContextOnActor(gp, { ContextName = FName("ActionMode_InSelection") })
    end)
    return ok and r == true
end
-- "her spell menu is open" is a flag on her wizard that keeps her from opening it again; it is taken off when no
-- menu is open and the game left it on (the menu was closed for the other wizard)
function spells.flag(menu)
    spells.n = (spells.n or 0) + 1
    if menu or not spells.on or spells.n % 5 ~= 0 then spells.stuck = menu and 0 or spells.stuck return end
    local lib = StaticFindObject("/Script/ControlMapper.Default__ContextFilterComponent")
    local gp, ctx = HL_HER(), { ContextName = FName("ActionMode_InSelection") }
    if not valid(gp) or not lib:GetContextOnActor(gp, ctx) then spells.stuck = 0 return end
    spells.stuck = (spells.stuck or 0) + 1
    if spells.stuck >= 3 then lib:SetContextOnActor(gp, ctx, false) spells.stuck = 0 log("spells: her menu flag was still on, taken off") end
end

function hud.offset(class, name)
    local at = 0
    pcall(function() StaticFindObject(class):ForEachProperty(function(p) if p:GetFName():ToString() == name then at = p:GetOffset_Internal() end end) end)
    return at
end
-- Her wizard was never signed up for what her own controller finds in front of her (his is, for his), so the game never
-- made her a prompt. The names are the ones his wizard is signed up with.
function hud.hears()
    local pawn, n = HL_HER(), 0
    pcall(function()
        for _, c in ipairs(created:K2_GetComponentsByClass(StaticFindObject("/Script/Cognition.CognitionComponent"))) do
            local eyes = c:get()
            for d, f in pairs({ TargetSightedDelegate = "TargetSighted", TargetChangedDelegate = "TargetChanged", TargetLostDelegate = "TargetLost", CameraStickLastMovedDelegate = "CameraStickLastMovedChanged" }) do
                local there = false
                for _, b in ipairs(eyes[d]:GetBindings()) do if valid(b.Object) and addrOf(b.Object) == addrOf(pawn) then there = true end end
                if not there then eyes[d]:Add(pawn, FName(f)) end
                n = n + 1
            end
        end
    end)
    return n
end
-- Her own clothes and looks (v58). In the game's database both wizards are 'Player0', so one row said what both wear.
-- She gets two temporary tables, filled with his rows and then her own choices; the module sends her questions there
-- (hl_gear_on). A temporary table is no part of a save. Her choices are kept per character in a file of the mod.
-- The items themselves stay one shared collection.
local gear = { on = false, FILE = spells.GEAR, SLOTS = { "HEAD", "OUTFIT", "BACK", "NECK", "HAND", "FACE" } }
function gear.op(sql) return StaticFindObject("/Script/DbGateway.Default__DbGateway"):DbOperate(sql, false) == true end
function gear.list(sql)
    local out, r = {}, {}
    if StaticFindObject("/Script/DbGateway.Default__DbGateway"):DbQuerySingleColumnStrings(sql, out) ~= true then return r end
    for _, v in pairs(out.Result or out.Results or out) do
        if type(v) ~= "string" and v.get then v = v:get() end
        r[#r + 1] = type(v) == "string" and v or v:ToString()
    end
    return r
end
spells.query = gear.list
function gear.lines() return spells.lines(gear.FILE) end
function gear.text()         -- what she wears and how she looks, in one line; a slot she left empty is "-"
    local worn, o = {}, {}
    for _, l in ipairs(gear.list("SELECT SlotID || ' ' || GearID || ' ' || GearVariation FROM HLGuestGear")) do
        local s, g, v = l:match("^(%S+) (%S+) (%S+)$")
        if s then worn[s:upper()] = g .. ":" .. v end
    end
    for _, s in ipairs(gear.SLOTS) do o[#o + 1] = "g:" .. s .. ":" .. (worn[s] or "-") end
    if gear.face then o[#o + 1] = "c:" .. gear.face end      -- v99: the character she plays as
    if gear.called then o[#o + 1] = "n:" .. gear.called:gsub(".", function(c) return string.format("%02x", c:byte()) end) end      -- v101: her name
    if gear.tone then o[#o + 1] = "v:" .. gear.tone .. ":" .. gear.dorm .. ":" .. gear.high end      -- v102: her voice, her dormitory
    for _, l in ipairs(gear.list("SELECT PresetType || ':' || PresetName FROM HLGuestLook ORDER BY PresetType")) do o[#o + 1] = "l:" .. l end
    if gear.looks then       -- v70: the look she put over the item on each place; "-" is the item's own
        local over = {}
        for _, l in ipairs(gear.list("SELECT SlotID || ' ' || GearAppearanceOverrideID FROM HLGuestOver WHERE GearAppearanceOverrideID IS NOT NULL")) do
            local p, g = l:match("^(%S+) ([%w_]+)$")
            if p then over[p:upper()] = g end
        end
        for _, p in ipairs(gear.SLOTS) do o[#o + 1] = "o:" .. p .. ":" .. (over[p] or "-") end
    end
    return table.concat(o, " ")
end
function gear.keep()
    if not gear.on or not gear.key then return end
    local ok, e = pcall(function()
        local text = gear.text()
        if text == gear.kept or not text:find("l:", 1, true) then return end
        local all = gear.lines()
        all[gear.key], gear.kept = gear.later(text), text
        spells.write(gear.FILE, all)
        log("gear: her clothes and looks kept for " .. (gear.who or gear.key))
    end)
    if not ok then log("gear: her clothes were not kept: " .. tostring(e)) end
end
function gear.later(text)    -- the line for the file: what this save does not have (spells.later) stays as she chose it
    return (text:gsub("([go]):(%u+):(%S+)", function(k, s, now) return k .. ":" .. s .. ":" .. spells.later(k, s, { name = now }).name end))
end
function gear.fill()
    local function need(sql) if not gear.op(sql) then error("refused by the database: " .. sql:sub(1, 60)) end end
    need("CREATE TEMP TABLE IF NOT EXISTS HLGuestGear (ActorID TEXT COLLATE NOCASE NOT NULL, SlotID TEXT COLLATE NOCASE NOT NULL, GearID TEXT COLLATE NOCASE NOT NULL, GearVariation TEXT COLLATE NOCASE DEFAULT None, PRIMARY KEY (ActorID, SlotID))")
    need("CREATE TEMP TABLE IF NOT EXISTS HLGuestLook (RegistryId TEXT COLLATE NOCASE NOT NULL, PresetType TEXT COLLATE NOCASE NOT NULL, PresetName TEXT COLLATE NOCASE NOT NULL, PRIMARY KEY (RegistryId, PresetType))")
    -- the body, voice and pronoun of "the player" (v59): saving a look also writes the body, and that was the host's
    need("CREATE TEMP TABLE IF NOT EXISTS HLGuestMisc (DataOwner TEXT COLLATE NOCASE NOT NULL, DataName TEXT COLLATE NOCASE NOT NULL, DataValue TEXT COLLATE NOCASE NOT NULL, PRIMARY KEY (DataOwner, DataName))")
    need("DELETE FROM HLGuestGear")
    need("DELETE FROM HLGuestLook")
    need("DELETE FROM HLGuestMisc")
    need("INSERT INTO HLGuestMisc SELECT DataOwner, DataName, DataValue FROM main.MiscDataDynamic WHERE DataName IN ('GenderRig', 'GenderVoice', 'GenderPronoun')")
    need("INSERT INTO HLGuestGear SELECT ActorID, SlotID, GearID, GearVariation FROM main.EquippedGearDynamic WHERE ActorID = 'Player0'")
    need("INSERT INTO HLGuestLook SELECT RegistryId, PresetType, PresetName FROM main.AvatarFullBodyPresetsDynamic WHERE RegistryId = 'Player0'")
    gear.looks, gear.face, gear.called, gear.tone, gear.dorm, gear.high = false, nil, nil, nil, nil, nil
    for k in pairs(spells.wait) do if not k:find("^spell") then spells.wait[k] = nil end end
    local kept, n, gone = gear.key and gear.lines()[gear.key], 0, 0
    if kept then
        local look = {}
        local face, called = kept:match(" c:([%w_]+)"), kept:match(" n:(%x+)")
        if called then
            called = called:gsub("%x%x", function(h) return string.char(tonumber(h, 16)) end)
            if not called:find("\t", 1, true) then called = called:find(" ", 1, true) and called:gsub(" ", "\t", 1) or called .. "\t" end      -- of v101: in one piece
            gear.call(called:match("^(.-)\t(.*)$"))
        end
        local tone, dorm, high = kept:match(" v:(%a+):(%a+):(%-?[012])")
        if (tone == "Male" or tone == "Female") and (dorm == "Witch" or dorm == "Wizard") then gear.tone, gear.dorm, gear.high = tone, dorm, math.tointeger(tonumber(high)) end
        for _, f in ipairs(gear.FACES) do if f == face then gear.face = f end end
        for part in kept:gmatch("%S+") do
            local s, g, v = part:match("^g:(%u+):([%w_]+):([%w_]+)$")
            local t, name = part:match("^l:([%w_]+):([%w_]+)$")
            if s then
                if #gear.list("SELECT GearID FROM main.GearItemsDynamic WHERE GearID = '" .. g .. "' AND GearVariation = '" .. v .. "'") == 1 then
                    need("INSERT OR REPLACE INTO HLGuestGear VALUES ('Player0', '" .. s .. "', '" .. g .. "', '" .. v .. "')")
                    n = n + 1
                else gone = gone + 1 spells.wait["g" .. s] = { name = g .. ":" .. v, now = true } end
            elseif t then look[#look + 1] = "('Player0', '" .. t .. "', '" .. name .. "')"
            else
                s = part:match("^g:(%u+):%-$")
                if s then need("DELETE FROM HLGuestGear WHERE SlotID = '" .. s .. "'") n = n + 1 end
            end
        end
        if #look > 0 then need("DELETE FROM HLGuestLook") need("INSERT INTO HLGuestLook VALUES " .. table.concat(look, ", ")) gear.rig() end
        gear.over(kept)
        if gone > 0 then for s, now in gear.text():gmatch("g:(%u+):(%S+)") do if spells.wait["g" .. s] then spells.wait["g" .. s].now = now end end end
        log("gear: her own for " .. (gear.who or gear.key) .. ": " .. n .. " of 6 slots, " .. #look .. " looks" .. (gone > 0 and ", " .. gone .. " not in this save, kept for later" or ""))
    else gear.over("") end
    return kept ~= nil
end
-- v70: the look put over an item belongs to the item in the game, so hers showed on him when he wore the same one, and was
-- gone when she wore another. Hers are one look for each place on the body, whatever she wears there. A view of the
-- collection shows them in place of the items' own; the module sends her questions about looks there (hl_gear_looks).
function gear.over(kept)
    local COLS = { "GearID", "GearVariation", "GearLevel", "OffenseStat", "DefenseStat", "CooldownStat", "GeneralAbility1", "GeneralAbility2", "GeneralAbility3",
                   "GearAppearanceOverrideID", "IsIdentified", "StatUpgrades", "GearTags" }
    local ok, e = pcall(function()
        local function need(sql) if not gear.op(sql) then error("refused by the database: " .. sql:sub(1, 60)) end end
        for i, c in ipairs(COLS) do
            COLS[i] = c ~= "GearAppearanceOverrideID" and "i." .. c
                or "CASE WHEN w.SlotID IS NULL THEN i.GearAppearanceOverrideID ELSE o.GearAppearanceOverrideID END AS GearAppearanceOverrideID"
        end
        need("CREATE TEMP TABLE IF NOT EXISTS HLGuestOver (SlotID TEXT COLLATE NOCASE NOT NULL PRIMARY KEY, GearAppearanceOverrideID TEXT COLLATE NOCASE)")
        need("CREATE TEMP VIEW IF NOT EXISTS HLGuestItems AS SELECT " .. table.concat(COLS, ", ") .. " FROM main.GearItemsDynamic i LEFT JOIN HLGuestGear w ON w.GearID = i.GearID AND w.GearVariation = i.GearVariation LEFT JOIN HLGuestOver o ON o.SlotID = w.SlotID")
        need("CREATE TEMP TRIGGER IF NOT EXISTS HLGuestItemsSet INSTEAD OF UPDATE ON HLGuestItems BEGIN INSERT OR REPLACE INTO HLGuestOver SELECT SlotID, NEW.GearAppearanceOverrideID FROM GearItems WHERE GearID = OLD.GearID; END")
        need("DELETE FROM HLGuestOver")
        local n = 0
        for p, g in kept:gmatch("o:(%u+):([%w_]+)") do
            need("INSERT OR REPLACE INTO HLGuestOver SELECT '" .. p .. "', GearID FROM GearItems WHERE GearID = '" .. g .. "'")
            n = n + 1
        end
        -- never kept before: she starts with the looks of the items she wears
        if n == 0 and not kept:find("o:", 1, true) then
            need("INSERT INTO HLGuestOver SELECT w.SlotID, i.GearAppearanceOverrideID FROM HLGuestGear w INNER JOIN main.GearItemsDynamic i ON w.GearID = i.GearID AND w.GearVariation = i.GearVariation WHERE i.GearAppearanceOverrideID IS NOT NULL")
        end
        local a, b = gear.list("SELECT COUNT(*) || '' FROM HLGuestItems")[1], gear.list("SELECT COUNT(*) || '' FROM main.GearItemsDynamic")[1]
        if not a or a ~= b then error("her view of the items has " .. tostring(a) .. " rows, the collection " .. tostring(b)) end
        gear.looks = true
        log("gear: looks of her own over " .. (gear.list("SELECT COUNT(*) || '' FROM HLGuestOver WHERE GearAppearanceOverrideID IS NOT NULL")[1] or "?") .. " of her items")
    end)
    if not ok then log("gear: the looks put over items stay shared: " .. tostring(e)) end
end
-- v99: she can play as one of the game's own characters (menu: "Play as"). The look is put on with the game's own look
-- change, the one behind its Polyjuice Potion. For the game she stays the player, so items, spells and numbers are hers;
-- the module (hl_face) keeps her equipment from being put over the character and gives her lines the character's voice.
gear.FACES = { "PoppySweeting", "SebastianSallow", "NatsaiOnai", "OminisGaunt", "AnneSallow", "GarrethWeasley", "ImeldaReyes", "AmitKakkar", "LeanderPrewett", "EverettClopton",
    "LucanBrattleby", "NellieOggspire", "EleazarFig", "PhineasBlack", "MatildaWeasley", "AesopSharp", "AbrahamRonen", "DinahHecat", "MirabelGarlick", "BaiHowin", "ChiyoKogawa",
    "MudiwaOnai", "SatyavatiShah", "GladwinMoon", "Sirona", "GerboldOllivander", "VictorRookwood", "Lodgok", "SanctuaryHouseElf", "NearlyHeadlessNick", "GreyLady", "Peeves" }
gear.names = {}
function gear.said(key, other)       -- one of the game's own texts, in its language
    local at = HL_TEXTS.now .. key
    if not gear.names[at] then
        local ok, t = pcall(function()
            local r = StaticFindObject("/Script/Phoenix.Default__PhoenixBPLibrary"):AVATranslate(key, "")
            return type(r) == "string" and r or r:ToString()
        end)
        gear.names[at] = ok and t ~= "" and t ~= key and t or other
    end
    return gear.names[at]
end
function gear.name(id) return id and gear.said(id, (id:gsub("(%l)(%u)", "%1 %2"))) or HL_TR("Own character") end
function gear.voice()        -- the module's part, and with nobody it is undone
    writeNativeIn(string.format("%d\n", gear.face and FName(gear.face):GetComparisonIndex() or 0))
    return (sessionNative("hl_face") or ""):find("face: ok", 1, true) ~= nil
end
function gear.mask(gp, x)    -- loads her wizard anew: as the character, or without one as she made her
    local s, me = StaticFindObject("/Script/Phoenix.Default__CustomizableCharacterShimHelper"), FName("Player0")
    local r = s:GetCharacterLookOverride(me)          -- the host may have a look over his own just now (the story's potion)
    local his = type(r) == "userdata" and r:ToString() or tostring(r)
    if his == "nil" or his == "" then his = "None" end
    if gear.face then s:SetCharacterLookOverride(me, FName(gear.face)) elseif his ~= "None" then s:RemoveCharacterLookOverride(me) end
    local ok, e = pcall(function() x:ReloadCharacter() end)
    if his ~= "None" then s:SetCharacterLookOverride(me, FName(his)) elseif gear.face then s:RemoveCharacterLookOverride(me) end
    if not ok then error(e) end
    log("gear: she is " .. (gear.face or "her own wizard"))
    return "wait"
end
function gear.be(face)       -- chosen in the menu; nil: her own wizard again
    if not gear.on or face == gear.face then return false end
    gear.face, gear.bare = face, gear.face ~= nil and face == nil
    if not gear.voice() and face then gear.face = nil log("gear: she cannot be " .. face .. ", see the native line above") return false end
    gear.rig()
    gear.keep()
    return gear.wear(true)
end
-- v101: her name, chosen in the menu or in the character creator; without one she is "Player 2" in the game's language.
-- v102: a first and a last name ("First<tab>Last"), by the rules of the game's own page: 12 letters each, no digits, none of its
-- list of signs, both or none, and nothing from its list of words (UI_BP_CharCreator_Finalize, UI_BP_InputButton).
gear.LETTERS, gear.NOT = 12, "1234567890!@#$%^&*()_=+[]{}\\|;:\",.<>/?*"
function gear.name2() return gear.called and gear.called:gsub("\t", " "):gsub(" $", "") .. "" or HL_TR("Player") .. " 2" end
function gear.word() return gear.called or HL_TR("Player") .. "\t2" end
function gear.clean(s, typing)      -- while it is being written a space may stand at the end
    if type(s) ~= "string" or not utf8.len(s) then return "" end
    local t = {}
    for _, c in ipairs(HL_CHARS(s)) do
        local n = utf8.codepoint(c)
        if #t < gear.LETTERS and n >= 32 and n ~= 127 and n < 0x10000 and (n < 0x2500 or n > 0x27FF) and not gear.NOT:find(c, 1, true) then t[#t + 1] = c end
    end
    s = table.concat(t)
    return typing and s or (s:gsub("^ +", ""):gsub(" +$", ""))
end
function gear.call(first, last)
    first, last = gear.clean(first), gear.clean(last)
    if first == "" then first, last = last, "" end
    gear.called = first ~= "" and first .. "\t" .. last or nil
end
-- The words the game does not take (for its language) are known to the last page of its character creator. One is made for
-- the question, never shown, and asked about each piece the creator itself would look at.
function gear.judge()
    local C = "/Game/UI/Menus/CharacterCreator/UI_BP_CharCreator_Finalize.UI_BP_CharCreator_Finalize"
    local c, pc = StaticFindObject(C .. "_C"), hostController()
    if not valid(c) then LoadAsset(C) c = StaticFindObject(C .. "_C") end
    if not valid(c) then error("its page is not there") end
    local p = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary"):Create(pc, c, pc)
    if not valid(p) then error("its page was not made") end
    p:SetupWizardWords()
    return function(w)
        local o = {}
        p:ValidatePlayerName(true, w, "Aa", o)
        return o.IsValidName == false
    end
end
function gear.banned(is, s, parts)       -- parts: any piece of four letters and more, and short words
    if not parts then return is(s) end
    local all_ = {}
    for w in s:gsub("[%-'`]", " "):gmatch("[^ ]+") do
        local t = HL_CHARS(w)
        if #t <= 3 and is(w) then return true end
        for _, c in ipairs(t) do all_[#all_ + 1] = c end
    end
    if #all_ <= 3 then return #all_ > 0 and is(table.concat(all_)) end
    for i = 1, #all_ - 3 do for j = i + 3, #all_ do if is(table.concat(all_, "", i, j)) then return true end end end
    return false
end
function gear.wrong(first, last)     -- what the game would say about it, and which of the two it is
    if first == "" and last == "" then return nil end      -- none: "Player 2"
    if first == "" or last == "" then return "PlayerNamingError_Empty", first == "" and 1 or 2 end
    local ok, r = pcall(function()
        local is = gear.judge()
        return gear.banned(is, first, true) and 1 or (gear.banned(is, last, true) or gear.banned(is, first .. " " .. last)) and 2
    end)
    if not ok then log("menu: the game's list of words: ERROR " .. tostring(r)) return nil end
    if r then return "PlayerNamingError_Restricted", r end
end
function gear.rig()          -- her body is the one her looks are made for; voice and dormitory go with it until she chooses them
    for _, l in ipairs(gear.list("SELECT PresetName FROM HLGuestLook WHERE PresetType = 'HEADSTYLE'")) do
        local b = l:match("^%a-(Female)") or l:match("^%a-(Male)")
        if b then
            gear.op("UPDATE HLGuestMisc SET DataValue = '" .. b .. "' WHERE DataName = 'GenderRig'")
            gear.op("UPDATE HLGuestMisc SET DataValue = '" .. (gear.tone or b) .. "' WHERE DataName = 'GenderVoice'")
            gear.op("UPDATE HLGuestMisc SET DataValue = '" .. (gear.dorm or b == "Female" and "Witch" or "Wizard") .. "' WHERE DataName = 'GenderPronoun'")
        end
    end
end
-- v102: how high her voice is (-2 to 2, "pitch" on the last page of the character creator). The game has one value for "the
-- player"; the sound engine lets everything that sounds have a value of its own. Her voice sounds at her head, the rest at
-- other parts of her; a part may be new later, so this is repeated. Without a choice hers is the host's, as before. One of
-- the game's characters speaks as recorded.
function gear.audio() return FindFirstOf("AvaAudio") end
function gear.sing()
    local gp = HL_HER()
    if not session.joined or not valid(gp) or not (gear.high or gear.face or gear.sung) then return end
    gear.sung = true
    local ok, e = pcall(function()
        local high = (gear.face and 0 or gear.high or gear.audio():GetPlayerVoicePitch()) + 0.0
        StaticFindObject("/Script/AkAudio.Default__AkGameplayStatics"):GetAkComponent(gp.Mesh, {}, FName("head"), { X = 0, Y = 0, Z = 0 }, 0)
        for _, c in ipairs(gp:K2_GetComponentsByClass(StaticFindObject("/Script/AkAudio.AkComponent"))) do c:get():SetRTPCValue(nil, high, 0, "Options_Player_Pitch") end
    end)
    if not ok and not gear.mute then gear.mute = true log("gear: her voice's pitch: ERROR " .. tostring(e)) end
end
function gear.join()
    gear.on, gear.kept, gear.run, gear.lvl = false, nil, (gear.run or 0) + 1, nil
    gear.key, gear.who = spells.character()
    local known, whose = pcall(gear.save)
    gear.whose = known and whose or ""
    local ok, own = pcall(gear.fill)
    if not ok then log("gear: shared with the host: " .. tostring(own)) return end
    gear.on = (sessionNative("hl_gear_on") or ""):find("gear: ok", 1, true) ~= nil
    if not gear.on then log("gear: shared with the host, see the native line above") return end
    if gear.looks then
        writeNativeIn("1\n")
        gear.looks = (sessionNative("hl_gear_looks") or ""):find("gear looks: ok", 1, true) ~= nil
    end
    if gear.face and not gear.voice() then gear.face = nil end
    gear.kept = gear.text()
    if own then gear.wear(true) end
    gear.sung = nil
    gear.sing()
    gear.numbers()
end
-- Puts her tables on her wizard: the clothes alone, or the looks too. A wizard that is still loading takes the next
-- step only afterwards (parts asked for earlier are overwritten), so the steps wait for each other.
function gear.wear(looks)
    if not gear.on or not valid(HL_HER()) then return false end
    gear.turn = (gear.turn or 0) + 1
    local mine, gp, steps, waited = gear.turn, HL_HER(), {}, 0
    local x = gp:GetComponentByClass(StaticFindObject("/Script/CustomizableCharacter.CustomizableCharacterComponent"))
    if gear.face then
        if looks then steps[1] = gear.mask end
        steps[#steps + 1] = function()      -- what the character has no recording of, she says as a player of the character's kind
            gear.op("UPDATE HLGuestMisc SET DataValue = '" .. (x.Gender == 1 and "Female" or "Male") .. "' WHERE DataName = 'GenderVoice'")
            gear.stats(1)
        end
    else
        if looks then steps = { gear.body, gear.look } end
        if looks and gear.bare then table.insert(steps, 1, gear.mask) end
        gear.bare = nil
        steps[#steps + 1] = gear.dress
    end
    local function go()
        if mine ~= gear.turn or not gear.on or not valid(gp) or not valid(x) then return end
        if x:IsLoading() and waited < 40 then waited = waited + 1 after(150, go) return end
        local step = table.remove(steps, 1)
        if not step then return end
        waited = 0
        local ok, r = pcall(step, gp, x)
        if not ok then log("gear: ERROR " .. tostring(r)) end
        if r == "wait" then after(150, go) else go() end
    end
    go()
    return true
end
function gear.stats(who) writeNativeIn(who .. "\n") sessionNative("hl_gear_stats") end      -- attack and defence: 1 hers, 2 his
function gear.dress(gp)
    StaticFindObject("/Script/Phoenix.Default__GearManager"):Get():UpdateGearOutfitItems(gp, true, true, "Player0")
    gear.stats(1)
end
function gear.types()        -- the game's own list of the kinds of looks
    if gear.kinds then return gear.kinds end
    local t = {}
    StaticFindObject("/Script/Phoenix.EAvatarPresetType"):ForEachName(function(n, v)
        local k = n:ToString():gsub("^.*::", "")
        if not k:find("_MAX", 1, true) then t[k:upper()] = v t[v] = k end
    end)
    gear.kinds = t
    return t
end
function gear.presets() return StaticFindObject("/Script/Phoenix.Default__AvatarPresetsManager"):Get() end
-- the other body first, when hers is not the one her looks are made for
function gear.body(gp, x)
    local want, has = nil, nil
    for _, l in ipairs(gear.list("SELECT PresetName FROM HLGuestLook WHERE PresetType = 'HEADSTYLE'")) do want = l:match("^%a-(Female)") or l:match("^%a-(Male)") end
    pcall(function() has = ({ F = "Female", M = "Male" })[x:GetSkeletalMeshName(FName("head")):ToString():match("^SK_Y([FM])_")] end)
    if not want or want == has then return end
    log("gear: from " .. tostring(has) .. " to " .. want)
    gear.presets():LoadFullBodyPreset(x, FName("Body" .. want .. "001"), nil, true, true)
    return "wait"
end
function gear.look(gp, x)
    local m, n, rows = gear.presets(), 0, gear.list("SELECT PresetType || ' ' || PresetName FROM HLGuestLook")
    for _, l in ipairs(rows) do
        local t, name = l:match("^(%S+) (%S+)$")
        local k = t and gear.types()[t:upper()]
        if k and m:LoadPreset(x, k, FName(name), nil, {}, true) then n = n + 1 end
    end
    log("gear: " .. n .. " of " .. #rows .. " looks put on her")
    return "wait"
end
-- one of the game's ready-made characters, "BodyFemale001" to "BodyMale015", becomes her look
function gear.choose(body)
    if not gear.on then return false end
    local ok, e = pcall(function()
        local g, names, rows = {}, {}, {}
        if not gear.presets():GetFullBodyAvatarPresetNames(FName(body), g, names) then error("not known: " .. body) end
        for k, v in pairs(names.OutPresetNames) do
            if type(k) == "userdata" then k = k:get() end
            if type(v) == "userdata" then v = v:type() == "RemoteUnrealParam" and v:get() or v end
            if type(v) ~= "string" then v = v:ToString() end
            local t = gear.types()[tonumber(k)]
            if t and v ~= "None" and v ~= "" then rows[#rows + 1] = "('Player0', '" .. t .. "', '" .. v .. "')" end
        end
        if #rows < 5 then error("only " .. #rows .. " parts") end
        if not (gear.op("DELETE FROM HLGuestLook") and gear.op("INSERT INTO HLGuestLook VALUES " .. table.concat(rows, ", "))) then error("refused by the database") end
        gear.tone, gear.dorm, gear.high = nil, nil, nil
    end)
    if not ok then log("gear: " .. body .. " not chosen: " .. tostring(e)) return false end
    gear.rig()
    gear.keep()
    return gear.wear(true)
end
-- Items somebody wears that are no longer in the collection. The equipment page takes off what it destroys, but only
-- for the one whose page it is; the other one follows when the menu closes.
gear.GONE = " GearID || GearVariation NOT IN (SELECT GearID || GearVariation FROM main.GearItemsDynamic)"
function gear.lost()
    return #gear.list("SELECT SlotID FROM main.EquippedGearDynamic WHERE ActorID = 'Player0' AND" .. gear.GONE)
end
function gear.opened() if gear.on then local ok, n = pcall(gear.lost) gear.had = ok and n or nil end end
function gear.save() return table.concat(gear.list("SELECT DataName || '=' || DataValue FROM main.MiscDataDynamic WHERE DataName IN ('PlayerFirstName', 'PlayerLastName') ORDER BY DataName"), " ") .. " " .. (spells.uid() or "") end
function gear.closed(shop, had, run)   -- a menu closed (shop: the hairdresser has already put the look on her): what changed for her goes onto her wizard and into the file
    if not gear.on or (run and run ~= gear.run) then return end
    if not run then
        had, gear.had = gear.had, nil
        -- v70: on the way to the main menu (or to another save) this menu closes over a collection that is not hers any more,
        -- and all she wears looks destroyed. So with anything gone it is asked again a little later; by then she has left.
        local ok, gone = pcall(function() return #gear.list("SELECT SlotID FROM HLGuestGear WHERE" .. gear.GONE) + gear.lost() end)
        if not ok or gone > 0 then
            run = gear.run
            after(1500, function() gear.closed(shop, had, run) end)
            return
        end
    end
    local was, now = gear.kept or "", nil
    local ok, e = pcall(function()
        if gear.save() ~= gear.whose then log("gear: another save is open; hers stay as they are") return end
        gear.op("DELETE FROM HLGuestGear WHERE" .. gear.GONE)
        now = gear.text()
        if had == 0 and gear.lost() > 0 then
            gear.op("DELETE FROM main.EquippedGearDynamic WHERE ActorID = 'Player0' AND" .. gear.GONE)
            StaticFindObject("/Script/Phoenix.Default__GearManager"):Get():UpdateGearOutfitItems(hostPawnNow(), true, true, "Player0")
            gear.stats(2)
            log("gear: the host took off what was destroyed")
        end
    end)
    if not ok then log("gear: ERROR " .. tostring(e)) end
    -- v104: only the character creator makes her her own wizard again (before, a new look for an item did it too)
    local made = gear.made
    gear.made = nil
    if not now or (now == was and not (made and gear.face)) then
        if shop and gear.face then gear.wear(true) end      -- the hairdresser has tried things on the character
        return
    end
    local function body(t) local o = {} for l in t:gmatch(" l:%S+") do o[#o + 1] = l end return table.concat(o) end
    local looks = body(now) ~= body(was)
    if made and gear.face then looks, gear.face, gear.bare = true, nil, true gear.voice() end
    gear.rig()
    gear.keep()
    gear.wear(looks and not shop or shop and gear.face ~= nil)
end
-- the equipment page asks "the player" for attack and defence: in a menu she opened these are hers
function gear.numbers()
    if gear.hooked then return end
    gear.hooked = true
    for _, n in ipairs({ "GetOffenseStat", "GetDefenseStat" }) do
        local ok, e = pcall(RegisterHook, "/Script/Phoenix.Biped_Player:" .. n, function() end, function(self)
            if not gear.on or not hud.padsHers then return end
            local gp = HL_HER()
            if valid(gp) and self:get():GetAddress() ~= gp:GetAddress() then return gp[n](gp) end
        end)
        if not ok then log("gear: her numbers are not shown on her page: " .. tostring(e)) end
    end
    -- v104: the page is headed by the name of the save (UI_BP_FG_GearScreen, SetPlayerInfo); in her menu it is the
    -- name player 2 chose, also while she plays as a character of the game (v107, the user's wish; the subtitles name that one)
    local ok, e = pcall(RegisterHook, "/Script/Phoenix.UIManager:GetPlayerName", function() end, function()
        if gear.on and session.joined and hud.padsHers then return gear.name2() end
    end)
    if not ok then log("gear: her name is not shown on her page: " .. tostring(e)) end
end
-- v80: talents. The points and the talents bought are the game's, but what they do is carried by a wizard. A wizard gets all
-- of them when it is made, hers too; one bought later the game puts on the host's, also when it was bought in her menu. The
-- other gets it here with the game's own function (v81: seen in play). They are no part of a save.
gear.WANT = "SELECT d.AbilityID || '=' || SUM(COALESCE(p.Level, 0)) FROM PerkDefinition d LEFT JOIN PerkDynamic p ON p.PerkID = d.PerkID WHERE d.AbilityID <> '' GROUP BY d.AbilityID"
function gear.talentsNow()
    local a, b = get(hostPawnNow(), "RPGAbilityComponent"), get(HL_HER(), "RPGAbilityComponent")
    local set = StaticFindObject("/Script/Phoenix.Default__RPGAbilitySettings")
    if not valid(a) or not valid(b) or not valid(set) then error("a part was not found") end
    local ids, keys, at = {}, {}, {}
    for _, l in ipairs(gear.list(gear.WANT)) do
        local id, n = l:match("^(.-)=(%d+)$")
        if id then
            local k = FName(id):GetComparisonIndex()
            ids[#ids + 1] = { id = id, want = tonumber(n) }
            keys[#keys + 1], at[k] = tostring(k), ids[#ids]
        end
    end
    if #ids == 0 then error("the game's list of talents is empty") end
    writeNativeIn(string.format("%.0f %.0f %.0f %d %s\n", addrOf(a), addrOf(b), addrOf(set), #keys, table.concat(keys, " ")))
    local r = sessionNative("hl_talents") or ""
    if not r:find("talents: ok", 1, true) then error("see the native line above") end
    for k, hers, his, id in r:gmatch(" (%d+):(%-?%d+)/(%-?%d+)([:,%d]*)") do
        local t = at[tonumber(k)]
        if t then
            t.hers, t.his = math.max(tonumber(hers), 0), math.max(tonumber(his), 0) t.known = tonumber(hers) ~= -2
            local v = { id:match("^:(%d+),(%d+),(%d+),(%d+)$") }      -- one of the wizard who has more of them
            if v[1] then
                for i = 1, 4 do v[i] = tonumber(v[i]) if v[i] >= 0x80000000 then v[i] = v[i] - 0x100000000 end end      -- the game's are signed
                -- in play the second one is called "b": the first use of a name decides about its letters
                t.guid = { A = v[1], B = v[2], C = v[3], D = v[4], a = v[1], b = v[2], c = v[3], d = v[4] }
                t.more = t.hers > t.his and 1 or 2
            end
        end
    end
    return ids, a, b
end
-- One the two have in different numbers: the list grew, so whoever has fewer gets it (bought in his menu or in hers); it
-- shrank, so whoever has more gives it back; it is as it was, so she follows him (some are given by a mission, not bought).
function gear.talents(why)
    if not hud.grown then return end
    local ok, e = pcall(function()
        local goal, put, took, odd, bought, seen = {}, 0, 0, 0, 0, nil
        for round = 1, 12 do
            local ids, a, b = gear.talentsNow()
            local more = false
            seen = gear.seen
            if not seen or seen.a ~= addrOf(a) or seen.b ~= addrOf(b) then seen = { a = addrOf(a), b = addrOf(b), of = {}, put = {} } gear.seen = seen end
            for _, t in ipairs(ids) do
                local was, n = seen.of[t.id], goal[t.id]
                if round == 1 then bought = bought + t.want end
                if t.known and not n then
                    if t.hers == t.his then n = t.his
                    elseif not was then n = (t.his > t.hers or why == "again") and t.his or nil      -- right after a load the game may not have put his on yet
                    elseif t.want > was.want then n = math.max(t.hers, t.his)
                    elseif t.want < was.want then n = math.min(t.hers, t.his)
                    else n = t.his end
                    if not n then odd = odd + 1 end
                    -- given back, and one of his was put on by this: the game does not know that one
                    if n and was and t.want < was.want and seen.put[t.id] then n = math.max(n - #seen.put[t.id], was.his - was.want + t.want, 0) end
                    goal[t.id] = n
                    if n then seen.of[t.id] = { want = t.want, his = n } end
                end
                if n then
                    for i, who in ipairs({ { b, t.hers }, { a, t.his } }) do
                        local c, has, own = who[1], who[2], i == 2 and seen.put[t.id] or {}
                        while has < n do
                            local g = c:AddAbility(FName(t.id), true)
                            if i == 2 then own[#own + 1] = g seen.put[t.id] = own end
                            has, put = has + 1, put + 1
                        end
                        local g = has > n and (table.remove(own) or (t.more == i and t.guid)) or nil
                        if g then c:RemoveAbility(g) has, took = has - 1, took + 1 end
                        more = more or has > n
                    end
                end
            end
            if not more then break end
        end
        log(string.format("talents: %s, %d bought; %d put on, %d taken off, %d not on him yet", why, bought, put, took, odd))
        local who = addrOf(HL_HER())
        if odd > 0 and why ~= "again" then after(6000, function() if session.joined and hud.on and addrOf(HL_HER()) == who then gear.talents("again") end end) end
    end)
    if not ok then log("talents: ERROR " .. tostring(e)) end
end
-- v80: her health bar grows with a new level as his does; the wizard's own health is raised in the module.
function gear.level()
    local m = StaticFindObject("/Script/Phoenix.Default__ExperienceManager"):Get()
    local now = valid(m) and m:GetExperienceLevel() or nil
    if type(now) ~= "number" or now < 1 then return end
    local was = gear.lvl
    gear.lvl = now
    if not was or was == now then return end
    local lib, bar = StaticFindObject("/Script/Phoenix.Default__UI_DB_Library"), get(get(get(created, "MyHUD"), "HUDWidgetRef"), "QuickHealthActions")
    local a, b = lib:GetMaxHealthForLevel(now), lib:GetMaxHealthForLevel(was)
    if valid(bar) and type(a) == "number" then
        bar:SetMaxHealth(a)
        if type(b) == "number" and a > b then bar:ShowLevelUpAnimation(math.floor(a - b)) end
    end
    log("grow: level " .. was .. " -> " .. now .. ", health " .. tostring(b) .. " -> " .. tostring(a) .. "; her bar " .. (valid(bar) and "follows" or "was not found"))
    sessionNative("hl_grow_status")
end
function gear.leave()
    gear.acClose("she leaves")
    gear.keep()
    gear.on = false          -- the module's part ends with hl_hud_disable
end
function hud.join(cls)
    if not hud.enabled then return end
    local hpc = hostController()
    local hw = get(get(hpc, "MyHUD"), "HUDWidgetRef")
    if not session.ev or not valid(hw) or not valid(cls) then log("hud: not given to her, the host's HUD or the event scope is missing") return end
    local tok, te = pcall(hud.taskHost, "join")
    if not tok then log("banner: ERROR " .. tostring(te)) end
    pcall(hud.spotsWatch)
    pcall(hud.ridesWatch)
    local ids = {}
    for i, o in ipairs({ StaticFindObject("/Script/UMG.UserWidget"), StaticFindObject("/Script/Engine.Actor"), hw,
                         get(hpc, "Player"), get(created, "Player"), UEHelpers.GetGameInstance(), StaticFindObject("/Script/Engine.HUD") }) do ids[i] = string.format("%.0f", addrOf(o)) end
    writeNativeIn(table.concat(ids, " ") .. "\n")
    local r = sessionNative("hl_hud_enable") or ""
    if not r:find("hud: ok", 1, true) then log("hud: not given to her, see the native line above") return end
    hud.on, hud.aimed = true, 0
    local snapped = snapManagers()
    local ok, e = pcall(function() created:ClientSetHUD(cls) end)
    local gh = get(created, "MyHUD")
    local gw = get(gh, "HUDWidgetRef")
    if not valid(gw) then log("hud: hers was not made (" .. tostring(ok) .. " " .. tostring(e) .. ")") hud.leave("no widget") return end
    -- the game starts the minimap once its map data is there, which is long past; it then takes player 0's
    -- controller by another way than the lookup the module answers
    local mm = get(gw, "Minimap")
    local mok, me = pcall(function() mm:BeginPlay() mm.PlayerController = created end)
    if not mok then log("hud: her minimap was not started: " .. tostring(me)) end
    if snapped then
        local more = {}
        local function pair(a, b)
            if #more < 90 and valid(a) and valid(b) and addrOf(a) ~= addrOf(b) then more[#more + 1] = string.format("%.0f %.0f", addrOf(a), addrOf(b)) end
        end
        pair(get(hpc, "MyHUD"), gh)
        for _, n in ipairs(hud.ROOTS) do pair(get(get(hpc, "MyHUD"), n), get(gh, n)) end
        pcall(function()
            gw:GetClass():ForEachProperty(function(p)
                if p:GetClass():GetFName():ToString() == "ObjectProperty" then
                    local n = p:GetFName():ToString()
                    pair(get(hw, n), get(gw, n))
                end
            end)
        end)
        snapBack(hpc, created, more)
    end
    -- what the game tells "the" HUD directly: about her own wizard it belongs to hers. Missions, mail,
    -- collections and showing or hiding stay with the host, who owns the progress.
    local about = {}
    for _, n in ipairs({ "SetCurrentTargetActor", "OnShowEnemyInfo", "OnSetEnemyData", "ShowMountHUD", "HideMountHUD", "ShowBroomHUD",
        "HideBroomHUD", "ShowBroomRaceHUD", "HideBroomRaceHUD", "ShowNoFlyHUD", "HideNoFlyHUD", "ShowOutOfAreaAlert", "HideOutOfAreaAlert",
        "UpdateOutOfAreaAlertTimer", "OnAddPickupNotification", "OnAddSpecialItemNotification", "OnAddTextTickerNotification",
        "SetAndShowHintMessage", "ClearHintMessage", "ShowConjurationUI", "ShowTransformationUI", "ShowCreatureNurturingHUD",
        "ShowCreatureCaptureHUD", "HideCreatureCaptureHUD" }) do
        local a = addrOf(StaticFindObject("/Game/UI/HUD/UI_BP_PhoenixHUDWidget.UI_BP_PhoenixHUDWidget_C:" .. n))
        if a ~= 0 then about[#about + 1] = string.format("%.0f", a) end
    end
    writeNativeIn(string.format("%.0f %.0f %.0f %.0f %.0f %d %s\n", addrOf(get(hpc, "MyHUD")), addrOf(gh),
        addrOf(StaticFindObject("/Game/Data/CallOuts/PhoenixHud.PhoenixHud_C:ToggleHUD")), addrOf(hw), addrOf(gw), #about, table.concat(about, " ")))
    sessionNative("hl_hud_mirror")
    writeNativeIn(string.format("%.0f %.0f\n", addrOf(StaticFindObject("/Game/UI/HUD/UI_BP_PhoenixHUDWidget.UI_BP_PhoenixHUDWidget_C:SetAndShowHintMessage")),
        addrOf(StaticFindObject("/Game/UI/HUD/UI_BP_PhoenixHUDWidget.UI_BP_PhoenixHUDWidget_C:ClearHintMessage"))))
    sessionNative("hl_hints_on")
    hud.banner(hw, gw)
    hud.lessons()
    hud.where()
    hud.layoutBack()
    hud.placed = hud.layout(hw)
    hud.layout(gw)
    hud.sign.tries = 0
    hud.signs()
    hud.partsWatch()
    hud.partsForget()
    hud.part.joined = true
    hud.body()
    local rig = StaticFindObject("/Script/SceneRig.Default__SceneRigPlayer")
    if valid(rig) then
        local cams = {}
        for _, m in ipairs(all("SceneRigCameraManager")) do if #cams < 64 then cams[#cams + 1] = string.format("%.0f", addrOf(m)) end end
        writeNativeIn(string.format("%.0f %.0f %d %s\n", addrOf(rig), addrOf(rig:GetClass()), #cams, table.concat(cams, " ")))
        sessionNative("hl_rigs_on")
        hud.cutOn()
        -- v90: "the player" of a scene is player one, whoever's turn it is (its camera went back and forth between the two)
        local lp = StaticFindObject("/Script/SceneRig.Default__Object_LocalPlayer")
        if valid(lp) then writeNativeIn(string.format("%.0f\n", addrOf(lp))) sessionNative("hl_scene_player_on") else log("scene player: its class was not found") end
    end
    -- v50: the menu manager's own memory of "the player" follows whoever's code runs
    local ui = FindFirstOf("UIManager")
    -- v51: and each player has their own prompt over a person or a chest, in their own half
    if valid(ui) then
        writeNativeIn(string.format("%.0f %d %d\n", addrOf(ui), hud.offset("/Script/Phoenix.UIManager", "InteractWidget"), hud.offset("/Script/UMG.WidgetComponent", "Widget")))
        sessionNative("hl_ui_on")
        -- v73: keyboard or controller is remembered for each player; whose the keyboard and mouse are is chosen in the menu
        writeNativeIn(string.format("%d %d %d\n", hud.keysHers and 0 or 1, FName("Gamepad_FaceButton_Bottom"):GetComparisonIndex(), FName("W"):GetComparisonIndex()))
        sessionNative("hl_devices_on")
        -- v92: the keyboard and mouse stay out of the other one's menu (his mouse took her cursor away in her spell window)
        hud.hisTold = nil
        writeNativeIn(string.format("%d\n", FName("Escape"):GetComparisonIndex()))
        sessionNative("hl_mouse_on")
        hud.over()
        hud.lines()
        hud.events()
        hud.lean()
        -- v60: her prompt is left out where only the host can start the talk
        local cls, t = StaticFindObject("/Script/Phoenix.ConversationComponent"), {}
        for i, p in ipairs({ hostPawnNow(), HL_HER() }) do pcall(function() t[i] = addrOf(p:GetComponentByClass(cls)) end) end
        if (t[1] or 0) ~= 0 and (t[2] or 0) ~= 0 then
            writeNativeIn(string.format("%.0f %.0f\n", t[1], t[2]))
            sessionNative("hl_talks_on")
        else log("talks: a wizard has no conversation part; her prompts stay as they are") end
    end
    if not hud.wheelHooked then
        local wok, we = pcall(RegisterHook, "/Script/UMG.UserWidget:AddToViewport", function(self)
            local ok2, e2 = pcall(function() hud.wheel(self:get()) end)
            if not ok2 and hud.wheelErr ~= tostring(e2) then hud.wheelErr = tostring(e2) log("half: item wheel ERROR " .. hud.wheelErr) end
        end)
        hud.wheelHooked = wok
        if not wok then log("half: the item wheel stays on the whole window: " .. tostring(we)) end
    end
    log("hud: her wizard hears of " .. hud.hears() .. " of 4 target messages")
    hud.grow()
    hud.rideOn, hud.rideNo = nil, nil
    local lok, le = pcall(hud.lens)
    if not lok then log("lens: ERROR " .. tostring(le)) end
    lok, le = pcall(hud.land)
    if not lok then log("land: ERROR " .. tostring(le)) end
    lok, le = pcall(hud.waits)
    if not lok then log("waits: ERROR " .. tostring(le)) end
    lok, le = pcall(hud.saves)
    if not lok then log("saves: ERROR " .. tostring(le)) end
    gear.talents("join")      -- before her spells: how many sets she has is a talent
    spells.join()
    gear.join()
    hud.voices()
    -- what the game sends once its wizard is ready; only her HUD takes them, they come from her wizard
    local gp, lib = HL_HER(), StaticFindObject("/Script/Hermes.Default__HermesBPLibrary")
    local sent = 0
    if pcall(function() lib:HermesExecuteAllAActor("BipedPlayerCreated", gp, gp) end) then sent = sent + 1 end
    for _, m in ipairs({ "ActionBarsInitialized", "UpdateActionBar" }) do
        if pcall(function() lib:HermesExecuteAllEvent(m, gp) end) then sent = sent + 1 end
    end
    local iok, ie = pcall(spells.item)
    if not iok then log("item: ERROR " .. tostring(ie)) end
    log("hud: hers is " .. name(gh) .. ", " .. sent .. " of 3 messages, placed " .. hud.place(hpc, 0, 0.5) .. " of his and " .. hud.place(created, 0.5, 1) .. " of hers")
end
-- v80: the ring around what she aims at, and the mark at the edge of the picture for the thing she will throw, are made
-- together with her controller. That is before she has a HUD, so both hung in the host's half. They are given to her here,
-- and looked at again once a second (the game may make the ring anew).
-- v109: the mark over an enemy or a beast (aimed at, "?" and "!", LB+RB, a beast's name) is there once for each player, in their
-- own half and about their own aiming and magic. The module makes the second one with the game's own function; here it gets
-- the marks that stood there before player 2 came. Hers go in hud.leave with her prompts.
function hud.over()
    local t, n = {}, 0
    for _, k in ipairs({ "Social", "Enemy", "Creature", "Blip", "SocialBlip" }) do t[#t + 1] = FName(k):GetComparisonIndex() end
    local list = {}
    for _, c in ipairs(all("CallOutComponent")) do
        pcall(function()
            local who = c:GetOwner()
            if n < 200 and valid(who) and c:GetFName():ToString():find("AlertCalloutComponent", 1, true) then n = n + 1 list[n] = string.format("%.0f %.0f", addrOf(c), addrOf(who)) end
        end)
    end
    -- what each player aims at is the game's own answer: the player's part for it, and the two senses that aim
    for _, o in ipairs({ get(created, "CognitionComponent"), get(hostController(), "CognitionComponent"), StaticFindObject("/Script/Phoenix.AISense_CogGroup_AutoTarget"), StaticFindObject("/Script/Phoenix.AISense_CogGroup_Aim") }) do
        t[#t + 1] = valid(o) and string.format("%.0f", addrOf(o)) or "0"
    end
    writeNativeIn(string.format("%s %d %s\n", table.concat(t, " "), n, table.concat(list, " ")))
    return sessionNative("hl_over_on")
end
hud.RINGS = { { "LockOnReticleActor", "Widget" }, { "OppugnoIndicatorActor", "WidgetComponent" } }
function hud.rings()
    local pc, n = created, 0
    local lp, panel = get(pc, "Player"), get(get(get(pc, "MyHUD"), "HUDWidgetRef"), "LockOnReticlePanel")
    if not hud.on or not valid(lp) or not valid(panel) then return 0 end
    for _, k in ipairs(hud.RINGS) do
        local a = get(pc, k[1])
        local c = get(a, k[2])
        if valid(a) and valid(c) then
            local o = a:GetOwner()
            if not valid(o) or addrOf(o) ~= addrOf(pc) then a:SetOwner(pc) end
            if addrOf(get(c, "OwnerPlayer")) ~= addrOf(lp) then
                local w = c:GetUserWidgetObject()
                c:SetOwnerPlayer(lp)      -- takes the picture off the host's half, and lets go of it
                if valid(w) then w:SetOwningPlayer(pc) c:SetWidget(w) end
                n = n + 1
            end
            local edge = get(a, "IndicatorScreenWidget")
            local up = valid(edge) and edge:GetParent() or nil
            if valid(edge) and (not valid(up) or addrOf(up) ~= addrOf(panel)) then
                local was, t = get(a, "OffscreenIndicatorHudSlot"), { own = false, size = { X = 0.5, Y = 0 } }
                if valid(was) then pcall(function() local s = was:GetSize() t.size = { X = s.X, Y = s.Y } t.own = was:GetAutoSize() == true end) end
                edge:RemoveFromParent()
                edge:SetOwningPlayer(pc)
                local s = panel:AddChildToCanvas(edge)
                s:SetAnchors({ Minimum = { X = 0, Y = 0 }, Maximum = { X = 0, Y = 0 } })
                s:SetPosition({ X = 0, Y = 0 })
                s:SetAlignment({ X = 0.5, Y = 0 })
                s:SetSize(t.size)
                s:SetAutoSize(t.own)
                a.OffscreenIndicatorHudSlot = s
                n = n + 1
            end
        end
    end
    if n > 0 then log("rings: " .. n .. " of her marks put in her half") end
    return n
end
-- v109: the signs over potion tables and plant pots (picture and time left) were in one half only: the table makes one widget, for
-- the host, or for player 2 if it was player 2 who started it. Now the other one gets a second one on the same table; each looks
-- at the camera of its own player by itself. The signs of beast pens and of the things that make materials take what they show from the pen: those have one
-- widget still, and it goes to player 2's half while only player 2 is near (reach, in m). Owner: this session; hud.tablesOff takes the second
-- ones away and gives the host what was player 2's.
hud.TABLES = {
    { "/Game/Gameplay/Nurturing/Brewing/BP_BrewingSite.BP_BrewingSite_C", "UI_BP_BrewingSite",
        function(w, a) w:SetBrewingSite(a) end, function(a) return a:GetBrewingSiteState() end, function(o) return o:GetOutputItemID() end },
    { "/Game/Gameplay/Nurturing/Herbology/Pots/Blueprints/BP_PlotStandard.BP_PlotStandard_C", "Widget",
        function(w, a) w["Set Herb Plot"](w, a) end, function(a) return a:GetPlotState() end, function(o) return o:GetPlantID() end },
    { "/Game/Gameplay/Sanctuary/Blueprints/Props/BP_SanctuaryItemGenerator.BP_SanctuaryItemGenerator_C", "WidgetComponent", reach = 10 },
    { "/Game/Gameplay/Sanctuary/Blueprints/Props/BP_Sanc_UniversalBeastPen.BP_Sanc_UniversalBeastPen_C", "PenInUseWidgetComponent", reach = 22 },
}
hud.twins, hud.lent = {}, {}
function hud.tableTo(c, w, pc)      -- a sign with one widget goes to this player's half
    local lp = get(pc, "Player")
    if not valid(lp) then return end
    local seen = w:GetVisibility()
    c:SetOwnerPlayer(lp)
    w:SetOwningPlayer(pc)
    c:SetWidget(w)
    w:SetVisibility(seen)
end
function hud.tableShow(t)      -- shown while the table shows its own (it puts it away when the potion is done, and while somebody works there)
    if not valid(t.a) or not valid(t.w) then return end
    local on = get(t.a, "bShouldShowHUD") ~= false
    if t.on ~= on then t.on = on t.w:SetVisibility(on and 3 or 1) end
end
function hud.tableTwin(k, a, c, w0)
    local first, key = w0:GetOwningPlayer(), addrOf(a)
    local pc = valid(first) and addrOf(first) == addrOf(created) and hostController() or created
    local t = hud.twins[key]
    if t and (not valid(t.a) or addrOf(t.a) ~= key or not valid(t.c) or not valid(t.w) or t.pc ~= addrOf(pc)) then
        if valid(t.c) then t.c:K2_DestroyComponent(t.c) end
        hud.twins[key], t = nil, nil
    end
    local state = k[4](a)
    if not valid(state) then return end
    if not t then
        local z = { X = 0, Y = 0, Z = 0 }
        local n = a:AddComponentByClass(StaticFindObject("/Script/UMG.WidgetComponent"), false, { Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Translation = z, Scale3D = { X = 1, Y = 1, Z = 1 } }, false)
        if not valid(n) then return end
        t = { a = a, c = n, pc = addrOf(pc) }
        n:SetWidgetSpace(1)
        n:SetDrawAtDesiredSize(true)
        n:SetOwnerPlayer(get(pc, "Player"))
        local at = c.RelativeLocation
        n:K2_SetRelativeLocation({ X = at.X, Y = at.Y, Z = at.Z }, false, {}, true)
        t.w = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary"):Create(pc, w0:GetClass(), pc)
        if not valid(t.w) then n:K2_DestroyComponent(n) return end
        n:SetWidget(t.w)
        hud.twins[key] = t
        hud.tableShow(t)
        log("tables: a second sign, for " .. (addrOf(pc) == addrOf(created) and "player 2" or "the host") .. ", on " .. a:GetClass():GetFName():ToString())
    end
    local what = string.format("%.0f %s", addrOf(state), k[5](state):ToString())
    if t.what ~= what then t.what = what k[3](t.w, a) end      -- something else in it now
end
function hud.tableEach(fn)      -- every table with a sign that is loaded: fn(its row above, the table, the component, the widget)
    for _, k in ipairs(hud.TABLES) do
        local class = HL_LOADED(k[1])      -- v113: most places have none of these; asked for by path, the four cost 90 ms every three seconds
        if valid(class) then
            local out = {}
            UEHelpers.GetGameplayStatics():GetAllActorsOfClass(UEHelpers.GetWorld(), class, out)
            for _, p in pairs(out) do
                local a = p:get()
                local c = valid(a) and get(a, k[2]) or nil
                local w = valid(c) and get(c, "Widget") or nil
                if valid(w) then fn(k, a, c, w) end
            end
        end
    end
end
function hud.tables()
    local h, g = hostPawnNow(), HL_HER()
    if not session.joined or not hud.on or not valid(created) or not valid(h) or not valid(g) then return end
    local lh, lg = h:K2_GetActorLocation(), g:K2_GetActorLocation()
    hud.tableEach(function(k, a, c, w)
        local l = a:K2_GetActorLocation()
        local function far(o) return ((l.X - o.X) ^ 2 + (l.Y - o.Y) ^ 2 + (l.Z - o.Z) ^ 2) ^ 0.5 / 100 end
        if not valid(w:GetOwningPlayer()) then hud.tableTo(c, w, hostController()) end      -- it was a player 2's who is gone
        if not k.reach then
            if far(lg) < 20 or far(lh) < 20 then hud.tableTwin(k, a, c, w) end
            return
        end
        local want, key = far(lg) <= k.reach and far(lh) > k.reach, addrOf(c)
        if want ~= (hud.lent[key] == true) then
            hud.tableTo(c, w, want and created or hostController())
            hud.lent[key] = want or nil
            log("tables: the sign of " .. a:GetClass():GetFName():ToString() .. " goes to " .. (want and "player 2" or "the host"))
        end
    end)
end
function hud.tablesOff(gone)      -- gone: the world they stood in is no more
    if not gone then
        for _, t in pairs(hud.twins) do if valid(t.c) then t.c:K2_DestroyComponent(t.c) end end
        if next(hud.twins) or next(hud.lent) then
            hud.tableEach(function(_, _, c, w)
                local pc = w:GetOwningPlayer()
                if valid(hostController()) and (not valid(pc) or valid(created) and addrOf(pc) == addrOf(created)) then hud.tableTo(c, w, hostController()) end
            end)
        end
    end
    hud.twins, hud.lent = {}, {}
end
-- v80: a new level, a lesson and a talent reach both wizards (the game tells only the first player's).
function hud.grow()
    hud.grown, hud.ringed = false, true
    local f = StaticFindObject("/Script/Phoenix.Biped_Character:IsDead")
    if valid(f) then
        writeNativeIn(string.format("%.0f\n", addrOf(f)))
        hud.grown = (sessionNative("hl_grow_on") or ""):find("grow: ok", 1, true) ~= nil
    end
    if not hud.grown then log("grow: what the host learns reaches her only when she joins again") end
    sessionNative("hl_rings_on")
    sessionNative("hl_duel_on")            -- a duel of the story is a duel for both, or nothing of player 2 reaches the opponent
    local ok, e = pcall(hud.rings)
    if not ok then hud.ringed = false log("rings: ERROR " .. tostring(e)) end
end
-- v70: what is said near a player is written in their half, her name is not his, and each has their own "said this a moment
-- ago". The distance is the game's own for unimportant lines (2100 when it does not answer).
function hud.voices()
    local ok, e = pcall(function()
        local near = 2100
        pcall(function() local v = StaticFindObject("/Script/Phoenix.Default__SubtitleSettings").AudioLowPrioritySuppressDistance if type(v) == "number" and v >= 500 and v <= 20000 then near = v end end)
        if HL_LANG() then log("language: " .. HL_TEXTS.now) end
        hud.word = gear.word()
        writeNativeIn(string.format("%d %s\n", math.floor(near), hud.word))
        sessionNative("hl_voices_on")
    end)
    if not ok then log("voices: ERROR " .. tostring(e)) end
end
-- v70: the photo mode is made for one player. While it is open his controller drives a camera of its own; when it ends the
-- game leaves the split off and sends every pad to the first player again. Seen by what his controller drives.
function hud.photo()
    local p = get(hostController(), "Pawn")
    local open = false
    if valid(p) then
        local k = addrOf(p)
        if hud.photoPawn ~= k then hud.photoPawn, hud.photoIs = k, p:GetClass():GetFName():ToString():find("DirectorCam") ~= nil end
        open = hud.photoIs
    end
    if open == (hud.photoOn or false) then return open end
    hud.photoOn = open
    if open then log("photo mode: opened") return true end
    hud.one = nil            -- the game changed the switch itself
    hud.single(false)
    cvarSet(0, hostController())
    local n = hud.sceneOf and 0 or hud.place(hostController(), 0, 0.5) + hud.place(created, 0.5, 1)
    log("photo mode: over; both halves and both pads again, placed " .. n .. "; her wizard " .. (valid(HL_HER()) and "there" or "MISSING"))
    return false
end
function hud.single(on)      -- the engine's own switch: the host's view on the whole screen, hers not drawn
    if (hud.one or false) == on then return end
    hud.one = on
    pcall(function() UEHelpers.GetGameplayStatics():SetForceDisableSplitscreen(UEHelpers.GetWorld(), on) end)
end
-- v49: a conversation, a shop or a cutscene of one of them gets the whole window and the other waits. The game plays
-- these through a camera of its own, so the sign is: a player looks through a camera that is not their own.
hud.cams = {}
function hud.scene(pc)
    local t = nil
    pcall(function() t = pc.PlayerCameraManager.ViewTarget.Target end)
    if not valid(t) then return false end
    local k = addrOf(t)
    local c = hud.cams[k]
    if not c or c[1] ~= name(t) then
        local n = t:GetClass():GetFName():ToString()
        c = { name(t), n:find("Camera") ~= nil and n:find("ThirdPerson") == nil }
        hud.cams[k] = c
        if c[2] then log("scene: a camera of the game, " .. n) end
    end
    return c[2]
end
-- Each looks through their own camera (v55). The map remembers the camera of the player who opened it and gives that one to
-- the host when it closes: after a map of hers, his half showed her view, and his camera died when she left. A camera belongs
-- to its player's camera manager; the last own one of each player is kept and given back when he looks through the other's.
hud.eyes = {}
function hud.eye()
    local pcs, cms = { created, hostController() }, {}
    for i, pc in ipairs(pcs) do cms[i] = addrOf(get(pc, "PlayerCameraManager")) end
    if #cms < 2 or cms[1] == 0 or cms[2] == 0 or cms[1] == cms[2] then return end
    for i, pc in ipairs(pcs) do
        local t = pc:GetViewTarget()
        local w = valid(t) and t:GetOwner() or nil
        if valid(w) then
            local a, e = addrOf(w), hud.eyes[i]
            if a == cms[i] then
                if (not e or e[1] ~= addrOf(t)) and not name(t):find("UICamera") then hud.eyes[i] = { addrOf(t), t } end
            elseif a == cms[3 - i] then
                local mine, from = e and e[2] or nil, "the last one"
                if not valid(mine) or addrOf(mine:GetOwner()) ~= cms[i] then
                    mine, from = nil, "found again"
                    for _, c in ipairs(all("BP_ThirdPersonCameraStackActor_C")) do
                        if valid(c) and valid(c:GetOwner()) and addrOf(c:GetOwner()) == cms[i] then mine = c end
                    end
                end
                if mine then pc:SetViewTargetWithBlend(mine, 0.0, 0, 0.0, false) end
                log("camera: " .. (i == 1 and "she" or "he") .. " looked through the other's; own camera " .. (mine and "given back (" .. from .. ")" or "NOT found"))
            end
        end
    end
end
-- A free place beside the host (v53): it was always the same side, now and then inside a wall or barrels. She is moved from
-- his place outwards with the engine's own collision check, to his right first, then left, then behind him; the first side
-- with room and a floor at his height is taken, otherwise the best one.
function hud.beside(gp, hp, up)
    local h, yaw = hp:K2_GetActorLocation(), hp:K2_GetActorRotation().Yaw
    local best, floor = nil, get(get(hp, "CharacterMovement"), "MovementMode") == 1
    hud.moved = true             -- by the mod: not a jump the other one has to follow
    local ok, e = pcall(function()
        local cap = gp.CapsuleComponent
        cap:IgnoreActorWhenMoving(hp, true)
        for _, a in ipairs({ 90, -90, 135, -135, 180, 45, -45 }) do
            local r = math.rad(yaw + a)
            gp:K2_SetActorLocation({ X = h.X, Y = h.Y, Z = h.Z + 20 }, false, {}, true)
            gp:K2_SetActorLocation({ X = h.X + 150 * math.cos(r), Y = h.Y + 150 * math.sin(r), Z = h.Z + 20 }, true, {}, false)
            local p, z = gp:K2_GetActorLocation(), nil
            local d = ((p.X - h.X) ^ 2 + (p.Y - h.Y) ^ 2) ^ 0.5
            if floor then
                gp:K2_SetActorLocation({ X = p.X, Y = p.Y, Z = p.Z - 150 }, true, {}, false)
                z = gp:K2_GetActorLocation().Z
                if p.Z - z > 80 then d = d - 1000 end      -- a drop
            end
            if not best or d > best.d + 20 then best = { X = p.X, Y = p.Y, Z = z or h.Z, d = d, a = a } end
            if d > 130 then break end
        end
        cap:IgnoreActorWhenMoving(hp, false)
    end)
    if not ok then log("beside: ERROR " .. tostring(e)) end
    if not best or best.d < 60 then return { X = h.X + 150.0, Y = h.Y, Z = h.Z + (up or 0) }, "no room found, the old spot" end
    return { X = best.X, Y = best.Y, Z = best.Z + (up or 0) }, string.format("%d degrees, %.0f away", best.a, best.d)
end
-- The spell menu and the item wheel stay in the half of the player who opened them (v60, asked for by the user). Both are
-- drawn for a whole window 1080 high, so they are laid out larger than the half and then shrunk to it: the blur and the dark
-- layer behind them fill the half exactly. At 0.5 they look like on a window half as big; the spell menu has room for more.
hud.size = { wheel = 0.5, spells = 0.55 }
function hud.half(w, who, s, up)
    local wl, pc = StaticFindObject("/Script/UMG.Default__WidgetLayoutLibrary"), hostController()
    local v, dpi = wl:GetViewportSize(pc), wl:GetViewportScale(pc)
    local W, H, top = v.X / dpi, v.Y / dpi / 2, who == 1 and 0.5 or 0
    if not (W > 100 and H > 100) then return false end
    up = up or 0
    w:SetPositionInViewport({ X = (W - W / s) / 2, Y = (H - H / s) / 2 - up }, false)      -- with stretched anchors these four are margins
    w:SetDesiredSizeInViewport({ X = (W - W / s) / 2, Y = (H - H / s) / 2 + up })
    w:SetAnchorsInViewport({ Minimum = { X = 0, Y = top }, Maximum = { X = 1, Y = top + 0.5 } })
    w:SetRenderScale({ X = s, Y = s })
    return true
end
-- The game puts the menu cursor at a place of the whole window; the same place of the smaller menu is meant. Asked again
-- later, only a cursor outside the half is moved (the game may set it a little after the menu is there).
function hud.cursor(who, s, again)
    local lib, top = StaticFindObject("/Script/Phoenix.Default__VirtualCursorFunctionLibrary"), who == 1 and 0.5 or 0
    if not valid(lib) or lib:IsVirtualCursorEnabled() ~= true then return end
    local p = lib:GetCursorPostion()
    local x, y = p.X, p.Y
    if again and y >= top and y <= top + 0.5 then return end
    if x < 0 or x > 1 or y < 0 or y > 1 then x, y = 0.5, 0.5 end
    lib:SetCursorPostion(hostController(), 0.5 + (x - 0.5) * s, top + 0.25 + (y - 0.5) * s)
end
function hud.cursors(who, s, open)
    for i, ms in ipairs({ 1, 150, 400 }) do
        after(ms, function()
            if not session.joined or not open() then return end
            local ok, e = pcall(hud.cursor, who, s, i > 1)
            if not ok then log("half: cursor ERROR " .. tostring(e)) end
        end)
    end
end
function hud.unhalf(w)       -- the whole window again
    pcall(function()
        w:SetPositionInViewport({ X = 0, Y = 0 }, false)
        w:SetDesiredSizeInViewport({ X = 0, Y = 0 })
        w:SetAnchorsInViewport({ Minimum = { X = 0, Y = 0 }, Maximum = { X = 1, Y = 1 } })
        w:SetRenderScale({ X = 1, Y = 1 })
    end)
end
-- v62: the task of the mission. The game shows it on the host's banner; the module repeats it on hers.
-- v87: the story writes its tasks to one line only, the last one made. Hers clears that when it goes, and the host's would get
-- no task any more (seen December 29: after a rejoin an old task stood there and the new ones went to hers). His signs off and
-- on again, with the game's own function. Not while a task is just coming up: then it is his already.
function hud.taskHost(tag)
    local b = get(get(get(hostController(), "MyHUD"), "HUDWidgetRef"), "UI_BP_MissionBanner_New")
    if not valid(b) then return end
    if b.IsBannerAnimationPlaying or b.StepUpdateInProgress then log("banner: a task is coming up, the host's line stays as it is (" .. tag .. ")") return end
    b:BeginOrEndPlay(true)
    b:BeginOrEndPlay(false)
    log("banner: the story writes to the host's line (" .. tag .. ")")
end
-- v87: a place of old magic (and that of a field guide page) keeps one player, the last one who came near, and only that one can use it. The story is the
-- host's ("This kind of thing should always pick player one"): when it takes her, it is given him, and whether he is inside.
function hud.spotsWatch()
    if hud.spotsOn then return end
    hud.spotsOn = true
    for _, c in ipairs({ "AncientMagicHotSpot", "FieldGuideHotSpot" }) do
        local ok, e = pcall(RegisterHook, "/Script/Phoenix." .. c .. ":PlayerIsInHotSpot", function() end, function(self, who)
            local good, err = pcall(function()
                if not session.joined or not valid(created) then return end
                local p, g, h = who:get(), HL_HER(), hostPawnNow()
                if not valid(p) or not valid(g) or not valid(h) or addrOf(p) ~= addrOf(g) then return end
                local s = self:get()
                local inside = s:IsOverlappingActor(h)
                s:PlayerIsInHotSpot(h, inside)
                log("place of old magic: the host's, he is " .. (inside and "inside" or "not there yet"))
            end)
            if not good and not hud.spotSaid then hud.spotSaid = true log("place of old magic: ERROR " .. tostring(err)) end
        end)
        if not ok then log("place of old magic: " .. c .. " takes whoever comes last: " .. tostring(e)) end
    end
end
-- v91: whoever gets on a broom while a race is on gets no broom display (boost, brake) from the game, which takes it for the
-- racer and leaves that place to the race's own (it asks the RaceManager in SetupPlayerOnBroom). Only the host races, so
-- player 2's half kept the item in hand instead. Her HUD is told what it is told without a race; getting off always takes
-- the display away again, race or not.
function hud.ridesWatch()
    if hud.ridesOn then return end
    hud.ridesOn = true
    local ok, e = pcall(RegisterHook, "/Script/Phoenix.FlyingBroom:SetupPlayerOnBroom", function() end, function(self, who)
        local good, err = pcall(function()
            if not session.joined or not hud.on or not valid(created) then return end
            local p, g = who:get(), HL_HER()
            if not valid(p) or not valid(g) or addrOf(p) ~= addrOf(g) then return end
            local w = get(get(created, "MyHUD"), "HUDWidgetRef")
            local d = get(w, "UI_BP_BroomHUD")
            if not valid(d) or d.IsShown ~= false then return end      -- the game has shown it already
            w:ShowBroomHUD(self:get())
            log("broom: her display was left out by the game (a race is on), shown now: " .. tostring(d.IsShown))
        end)
        if not good and not hud.rideSaid then hud.rideSaid = true log("broom: ERROR " .. tostring(err)) end
    end)
    if not ok then log("broom: no display for her while he races: " .. tostring(e)) end
end
function hud.banner(hw, gw)
    local C, t = "/Game/UI/HUD/Mission/UI_BP_MissionBanner_New.UI_BP_MissionBanner_New_C:", {}
    for _, n in ipairs({ "ShowBPStepBanner", "ShowBPMissionBanner", "ShowBPCelebrationBanner", "UpdateExistingStepBanner" }) do
        local a = addrOf(StaticFindObject(C .. n))
        if a ~= 0 then t[#t + 1] = string.format("%.0f", a) end
    end
    local a, b, e = get(hw, "UI_BP_MissionBanner_New"), get(gw, "UI_BP_MissionBanner_New"), StaticFindObject("/Script/Phoenix.MissionBannerWidget:BannerComplete")
    if not valid(a) or not valid(b) or not valid(e) or #t == 0 then log("banner: a part was not found; tasks show in his half only") return end
    writeNativeIn(string.format("%.0f %.0f %.0f %d %s\n", addrOf(a), addrOf(b), addrOf(e), #t, table.concat(t, " ")))
    sessionNative("hl_banner_on")
    hud.again = 15
end
-- v89: the task that is up when she joins or comes back stood in his half only until the next one. His banner's Blueprint
-- keeps what it was told last; hers is told the same (hl_banner_again). KEPT: parameter -> where the Blueprint keeps it.
hud.KEPT = { updateType = "_1", updateTitle = "_1", bannerText = "_1", bannerText2 = "_1", bShowTrackMission = "_1", objectiveText = "_2",
    objectiveChecked = "_2", objectiveCheckChanged = "_2", objectiveRuntimeValue1 = "_2", objectiveRuntimeValue2 = "_2", MissionDescription = "",
    MissionTypeIcon = "", MissionObjectiveIcon = "", ObjectiveTintColor = "_1" }
function hud.taskAgain()
    if not session.joined or not hud.on or hud.sceneOf or hud.one then return end
    hud.again = hud.again > 1 and hud.again - 1 or nil      -- about 15 s, then it is left as it is
    local a = get(get(get(hostController(), "MyHUD"), "HUDWidgetRef"), "UI_BP_MissionBanner_New")
    local b = get(get(get(created, "MyHUD"), "HUDWidgetRef"), "UI_BP_MissionBanner_New")
    if not valid(a) or not valid(b) or a.MissionStepsShowing ~= true then return end
    if b.MissionStepsShowing == true then hud.again = nil return end
    if a.StepUpdateInProgress == true or b.StepUpdateInProgress == true then return end      -- later
    hud.again = nil
    local C, at, t, text = "/Game/UI/HUD/Mission/UI_BP_MissionBanner_New.UI_BP_MissionBanner_New_C", {}, {}, -1
    local all, one = StaticFindObject(C .. ":ExecuteUbergraph_UI_BP_MissionBanner_New"), StaticFindObject(C .. ":ShowBPStepBanner")
    local frame = hud.offset(C, "UberGraphFrame")
    if not valid(all) or not valid(one) or frame == 0 then log("banner: the last task cannot be told again, a part was not found") return end
    all:ForEachProperty(function(p) at[p:GetFName():ToString()] = p:GetOffset_Internal() end)
    local good = true
    one:ForEachProperty(function(p)
        local n = p:GetFName():ToString()
        local k = hud.KEPT[n] and at["K2Node_Event_" .. n .. hud.KEPT[n]]
        if not k then good = false return end
        if n == "bannerText" then text = p:GetOffset_Internal() end
        t[#t + 1] = p:GetOffset_Internal() .. " " .. k
    end)
    if not good or #t ~= 14 or text < 0 then log("banner: the last task cannot be told again, " .. #t .. " parts") return end
    writeNativeIn(string.format("%d %.0f %d %d\n%s\n", frame, addrOf(one), text, #t, table.concat(t, "\n")))
    sessionNative("hl_banner_again")
end
-- v81: the name of the place they come to. The game shows it on the host's HUD only, and the two are never far apart; hers
-- shows it with the game's own function (his keys, no second sound).
function hud.where()
    if hud.whereHooked then return end
    local C = "/Game/UI/HUD/HudZoneNotification/UI_BP_HUD_ZoneNotification.UI_BP_HUD_ZoneNotification_C:DisplayNotificationBP"
    if not valid(StaticFindObject(C)) then log("place: the name of a place shows in his half only, a part was not found") return end
    local ok, e = pcall(RegisterHook, C, function(self)
        if not session.joined or not hud.on then return end
        local good, err = pcall(function()
            local gw = get(get(created, "MyHUD"), "HUDWidgetRef")
            local a = get(get(get(hostController(), "MyHUD"), "HUDWidgetRef"), "HUD_ZoneNotification")
            if not valid(gw) or not valid(a) or self:get():GetAddress() ~= a:GetAddress() then return end
            local function key(t)      -- a line that is not shown now has none
                local s = t:GetVisibility() ~= 1 and t.LocalizationKey:ToString() or ""
                return FName(s ~= "" and s or "None")
            end
            local none = FName("None")
            gw:ShowZoneNotification(key(a.ZoneNotification_Header), key(a.ZoneNotification_Label), none, none, 5.0, false)
        end)
        if not good and not hud.whereSaid then hud.whereSaid = true log("place: ERROR " .. tostring(err)) end
    end)
    hud.whereHooked = ok
    log("place: names of places show in both halves " .. tostring(ok) .. (ok and "" or " " .. tostring(e)))
end
-- v85: the HUD is made for a picture 1080 high; in a half (540) what hangs from the middle by a fixed distance leaves it.
-- Found with tools/kit_layout.py in all 116 parts of the HUD. y: its new distance, s: its size.
hud.PLACES = {
    { "AsyncSpecialItemNotification", nil, -145, 0.7 },              -- "... unlocked"
    { "AsyncFastTravelUnlockedNotification", nil, -60, 0.7 },        -- a Floo flame found
    { "AsyncCompanionLevelNotification", nil, -110, 0.7 },           -- v91: a companion's new level (its glow left the half)
    { "UI_BP_NoFlyHud", nil, -155 },
    { "ChallengeHUD", "WaveLabel", -120 },
    { "UI_BP_BroomRaceHUD", "CountDownGroup", -120 },
    { "UI_BP_BroomRaceHUD", "BestTimeResultsPopup", 110, 0.75 },
    { "UI_BP_BroomRaceHUD", "EndOfRaceTimePanel", 290, 0.8 },
}
function hud.layout(w)         -- gives back what it changed, for hud.layoutBack
    local t = {}
    for _, p in ipairs(hud.PLACES) do
        local ok, e = pcall(function()
            local x = get(w, p[1])
            if p[2] then x = get(x, p[2]) end
            local s = get(x, "Slot")
            assert(valid(x) and valid(s), "not found")
            local at, size = s:GetPosition(), x.RenderTransform.Scale
            local was = { x = x, s = s, X = at.X, Y = at.Y, sx = size.X, sy = size.Y }
            s:SetPosition({ X = was.X, Y = p[3] })
            if p[4] then x:SetRenderScale({ X = p[4], Y = p[4] }) end
            t[#t + 1] = was
        end)
        if not ok then log("layout: " .. p[1] .. " " .. tostring(p[2] or "") .. " stays: " .. tostring(e)) end
    end
    return t
end
function hud.layoutBack()
    for _, o in ipairs(hud.placed or {}) do
        pcall(function()
            if not valid(o.x) or not valid(o.s) then return end
            o.s:SetPosition({ X = o.X, Y = o.Y })
            o.x:SetRenderScale({ X = o.sx, Y = o.sy })
        end)
    end
    hud.placed = nil
end
-- v85: "... unlocked" (a spell, a special piece) is about both: player 2 uses what the host has learned. The game tells one
-- HUD; the other one shows the same with its own sign. It is not put in the game's queue a second time, so that nothing
-- after it waits or is left out.
hud.sign = { n = 0 }
function hud.signs()
    local q, C = hud.sign, "/Game/UI/HUD/SpecialNotification/UI_BP_SpecialNotification.UI_BP_SpecialNotification_C:OnDisplaySpecialNotification"
    if q.on or (q.tries or 0) >= 60 then return end
    q.tries = (q.tries or 0) + 1
    if not valid(HL_LOADED(C)) then
        if q.tries == 60 then log("signs: a new spell shows in one half only, a part was not found") end
        return
    end
    local ok, e = pcall(RegisterHook, C, function(self)
        if not session.joined or not hud.on then return end
        local good, err = pcall(function()
            local me, w = self:get():GetAddress(), hud.signOf()
            local i = valid(w[1]) and w[1]:GetAddress() == me and 1 or valid(w[2]) and w[2]:GetAddress() == me and 2 or nil
            if i then q.n = q.n + 1 hud.signShow(i, q.n) end
        end)
        if not good and not q.said then q.said = true log("signs: ERROR " .. tostring(err)) end
    end)
    q.on = ok
    log("signs: what is unlocked shows in both halves " .. tostring(ok) .. (ok and "" or " " .. tostring(e)))
    if not ok then q.tries = 60 end
end
function hud.signOf()          -- 1 hers, 2 his
    local t = {}
    for i, pc in ipairs({ created, hostController() }) do
        t[i] = get(get(get(get(pc, "MyHUD"), "HUDWidgetRef"), "AsyncSpecialItemNotification"), "ChildWidgetInstance")
    end
    return t
end
function hud.signShow(i, n)
    local function both()      -- the two signs, while this one is still the newest
        if hud.sign.n ~= n or not session.joined or not hud.on then return end
        local w = hud.signOf()
        if valid(w[i]) and valid(w[3 - i]) then return w[i], w[3 - i] end
    end
    local function picture(a, b)      -- only the picture itself: hers keeps its size and colour
        local p = a.specialItemIcon.Brush.ResourceObject
        if valid(p) then b.specialItemIcon:SetBrushResourceObject(p) end
    end
    after(60, function()
        local a, b = both()
        if not a then return end
        local name, head = a.ItemName:ToString(), a.newItem_Header.LocalizationKey:ToString()
        if name == "" then return end
        b.NewItemLabel:SetTextKey(name)
        if head ~= "" then b.newItem_Header:SetTextKey(head) end
        picture(a, b)
        hud.sign.open = b
        b.TheBorder:SetVisibility(4)
        b:PlayAnimation(b.ShowSpecialNotification, 0, 1, 0, 1, false)
        log("signs: " .. name .. " in " .. (i == 2 and "her" or "his") .. " half too")
    end)
    for _, ms in ipairs({ 250, 700, 1500 }) do       -- the picture is loaded a little later
        after(ms, function() local a, b = both() if a then picture(a, b) end end)
    end
    after(3060, function() local a, b = both() if a then b:PlayAnimation(b.HideSpecialNotification, 0, 1, 0, 1, false) end end)
    after(4600, function() local a, b = both() if a then b.TheBorder:SetVisibility(1) hud.sign.open = nil end end)
end
function hud.signsOff()        -- she leaves while one of them is up
    hud.sign.n = hud.sign.n + 1
    if valid(hud.sign.open) then hud.sign.open.TheBorder:SetVisibility(1) end
    hud.sign.open = nil
end
-- v98: experience and a new level are about both, but the game shows them on one HUD (the host's). The other half shows the
-- same with a badge of its own, which follows the game's: texts, the bar and the movements. The other HUD's own badge is not
-- used: it would wait in the game's queue of messages, save the game and make the light of a new level a second time.
-- Owner: the session. Taken away when player 2 leaves (hud.xpOff).
hud.xps = { copy = {}, ANIMS = { "showXPCrest", "ShowXPText", "showTextBackgroundAnim", "showLevelUpText", "showLevelUpBanner", "HideXPText",
    "HideLevelUpText", "hideTextBackgroundAnim", "FadeOut" }, ENDS = { "showXPCrest", "showLevelUpText", "FadeOut" } }
function hud.xpOf(i)           -- the badge of a HUD: 1 hers, 2 his
    local pc = hostController()
    if i == 1 then pc = created end
    return get(get(get(pc, "MyHUD"), "HUDWidgetRef"), "XpMeter"), pc
end
function hud.xpCopy(i)
    local q, m, pc = hud.xps, hud.xpOf(i)
    local parent = valid(m) and m:GetParent() or nil
    local c = q.copy[i]
    if c and valid(c.w) and c.of == addrOf(m) then return c end
    assert(valid(parent) and valid(m.Slot), "its place was not found")
    local w = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary"):Create(pc, m:GetClass(), pc)
    assert(valid(w), "it was not made")
    for _, n in ipairs(q.ENDS) do      -- what the game does when a movement is over: once is enough
        w:UnbindAllFromAnimationStarted(w[n])
        w:UnbindAllFromAnimationFinished(w[n])
    end
    w:SetVisibility(1)
    local s = parent:AddChildToCanvas(w)
    local a, l = m.Slot:GetAnchors(), m.Slot:GetAlignment()
    s:SetAnchors({ Minimum = { X = a.Minimum.X, Y = a.Minimum.Y }, Maximum = { X = a.Maximum.X, Y = a.Maximum.Y } })
    s:SetAlignment({ X = l.X, Y = l.Y })
    s:SetAutoSize(m.Slot:GetAutoSize())
    s:SetZOrder(m.Slot:GetZOrder())
    c = { w = w, of = addrOf(m), slot = s }
    q.copy[i] = c
    return c
end
function hud.xpShow(a, b, c)   -- once more like the game's: a; b: the badge of the other HUD, for the place
    local w, q = c.w, hud.xps
    for _, n in ipairs({ "XPtext", "LevelUpText", "PlayerLevel" }) do
        local t = a[n]:GetText()
        local s = t:ToString()
        if c[n] ~= s then c[n] = s w[n]:SetText(t) end
    end
    local h, k = a.HealthIncreaseTag, w.HealthIncreaseTag
    local t = h.HealthGain:GetText()
    if c.health ~= t:ToString() then
        local l = h.gainTextBorder.ContentColorAndOpacity
        c.health = t:ToString()
        k.HealthGain:SetText(t)
        k.gainTextBorder:SetContentColorAndOpacity({ R = l.R, G = l.G, B = l.B, A = l.A })
        k.HealthGainBox:SetRenderOpacity(h.HealthGainBox.RenderOpacity)
    end
    local o = a.XPHorizontalBox.RenderOpacity                 -- "+80 EXP" goes when the new level comes
    if w.XPHorizontalBox.RenderOpacity ~= o then w.XPHorizontalBox:SetRenderOpacity(o) end
    local from, to = a.XPFill_Image:GetDynamicMaterial(), w.XPFill_Image:GetDynamicMaterial()
    if valid(from) and valid(to) then to:SetScalarParameterValue(FName("Amount"), from:K2_GetScalarParameterValue(FName("Amount"))) end
    for _, n in ipairs(q.ANIMS) do
        local on = a:IsAnimationPlaying(a[n])
        if on and not c[n] then w:PlayAnimation(w[n], a:GetAnimationCurrentTime(a[n]), 1, a:IsAnimationPlayingForward(a[n]) and 0 or 1, 1, false) end
        c[n] = on
    end
    if not c.on then
        local p, sz, o = b.Slot:GetPosition(), b.Slot:GetSize(), b.RenderTransformPivot
        c.slot:SetPosition({ X = p.X, Y = p.Y })
        c.slot:SetSize({ X = sz.X, Y = sz.Y })
        w:SetRenderTransformPivot({ X = o.X, Y = o.Y })
        w:SetRenderScale({ X = b.RenderTransform.Scale.X, Y = b.RenderTransform.Scale.Y })
    end
    local v = a:GetVisibility()
    if c.on ~= v then c.on = v w:SetVisibility(v) end
end
function hud.xp()              -- ten times a second while both are there
    local q = hud.xps
    if q.off then return end
    for i = 1, 2 do
        local a, c = hud.xpOf(i), q.copy[3 - i]
        local shown = valid(a) and a:GetVisibility() ~= 1 and #a.NotificationData > 0
        if shown and valid(hud.xpOf(3 - i)) then
            c = hud.xpCopy(3 - i)
            if not c.on then log("xp: in " .. (i == 2 and "her" or "his") .. " half too") end
            hud.xpShow(a, hud.xpOf(3 - i), c)
        elseif c and c.on then
            if valid(c.w) then c.w:StopAllAnimations() c.w:SetVisibility(1) end
            q.copy[3 - i] = { w = c.w, of = c.of, slot = c.slot }
        end
    end
end
function hud.xpOff()
    for _, c in pairs(hud.xps.copy) do if valid(c.w) then c.w:RemoveFromParent() end end
    hud.xps.copy = {}
end
-- v85: the automatic aim (the white line around things belongs to it) is a lesson of the first mission. The game ties each
-- controller to that lesson as it starts (+2B1D110), by way of its wizard; hers has no wizard yet at that moment. It is told
-- here, with the game's own function.
function hud.aimState()        -- for the log: is the automatic aim on, hers and his
    local t = {}
    for i, pc in ipairs({ created, hostController() }) do
        local ok, on = pcall(function() local s = pc:GetAutoTargetSense() return valid(s) and pc:IsSenseEnabled(s) end)
        t[i] = ok and tostring(on) or "?"
    end
    return "hers " .. t[1] .. ", his " .. t[2]
end
function hud.aimLesson()
    local c = get(hostPawnNow(), "ContextFilterComponent")
    local g = valid(c) and c:GetGameLogicObject() or nil
    local p = valid(g) and g:GetReferenceToPropBitfield({ ElementName = FName("TutorialAllows_AutoTarget") }) or nil
    if not valid(p) then return end
    local v = p:GetCachedValue()
    if type(v) ~= "boolean" then return end
    local k = tostring(v) .. addrOf(created)
    if hud.aimTold == k then return end
    local first = not hud.aimTold or not hud.aimTold:find(string.format("%d", addrOf(created)), 1, true)
    hud.aimTold = k
    if v and first then return end      -- allowed from the start, as hers is
    local was = hud.aimState()
    created:TutorialAutoTargetBitChanged(v)
    log("lessons: her automatic aim " .. (v and "on" or "off") .. ", as his (before: " .. was .. "; now: " .. hud.aimState() .. ")")
end
-- v82: some missions hide parts of the HUD: the ancient magic bar in the duels, and also spells, health and items while the
-- host is disguised. They tell the host's HUD only. What a level's own script hides or shows on one HUD is done on the
-- other too, in that script's name, as the game keeps who hid what. "All" stays the host's: the game does it while it holds
-- only him still (a choice in a talk). A broom, swimming or a game table names no level and concerns one wizard.
hud.part = { host = 0, list = {} }
function hud.partsWatch()      -- from the start of the game on, so that joining in the middle of such a mission works too
    local q, level = hud.part, StaticFindObject("/Script/Engine.LevelScriptActor")
    if q.on or q.off then return end
    if not valid(level) or not valid(StaticFindObject("/Script/Phoenix.PhoenixHUD:HideHUDGroup")) then return end
    for i, n in ipairs({ "ShowHUDGroup", "HideHUDGroup" }) do      -- without the first the second must not be
        local ok, e = pcall(RegisterHook, "/Script/Phoenix.PhoenixHUD:" .. n, function(self, group, by)
            local good, err = pcall(function()
                if q.busy then return end
                local p = by:get()
                if valid(p) and p:IsA(level) then hud.partsHear(addrOf(self:get()), group:get():ToString(), p, i == 2) end
            end)
            if not good and not q.said then q.said = true log("mission parts: ERROR " .. tostring(err)) end
        end)
        if not ok then q.off = true log("mission parts: what a mission hides is hidden in his half only: " .. tostring(e)) return end
    end
    q.on = true
end
function hud.partsHost(at)      -- a new HUD of his has nothing hidden yet
    local q = hud.part
    if q.host == at then return end
    q.host = at
    for k, e in pairs(q.list) do
        e.on, e.his = false, false
        if not e.hers then q.list[k] = nil end
    end
end
function hud.partsHear(at, group, p, hide)
    local q, name = hud.part, group:lower()
    if name == "all" then return end
    local side = session.joined and at == addrOf(get(created, "MyHUD")) and "hers" or "his"      -- her turn: "the player" is she
    hud.partsHost(side == "his" and at or addrOf(get(hostController(), "MyHUD")))
    local k = name .. string.format("|%.0f", addrOf(p))
    local e = q.list[k]
    if not e then
        if not hide then return end
        e = { group = group, p = p, his = false, hers = false }
        q.list[k] = e
    end
    e.on, e[side], q.new = hide, hide, true
    if not hide and not e.his and not e.hers then q.list[k] = nil end
end
-- the duels also refuse the finishing move to "the player"
function hud.partsFinish(side, gone)
    local lib, v = StaticFindObject("/Script/GameLogicRuntime.Default__GameLogicComponent"), { ElementName = FName("CriticalFinishersDisabledStack") }
    local he, she = hostPawnNow(), HL_HER()
    if not valid(lib) or not valid(he) or not valid(she) then return end
    lib:SetInt32Variable_OnActor(side == "hers" and she or he, v, not gone and tonumber(lib:GetInt32Variable_OnActor(side == "hers" and he or she, v)) or 0)
end
function hud.partsApply()
    local q, n = hud.part, 0
    local huds = { his = get(hostController(), "MyHUD"), hers = get(created, "MyHUD") }
    local gw = get(huds.hers, "HUDWidgetRef")
    if not session.joined or not hud.on or not valid(huds.his) or not valid(gw) then return 0 end
    q.new = nil
    hud.partsHost(addrOf(huds.his))
    if q.joined then      -- a join counts the spell sets anew, and the game then puts their small sign back on his hidden ring
        q.joined = nil
        for _, e in pairs(q.list) do
            if e.on and e.his and valid(e.p) and e.group:lower() == "actionring" then
                q.busy = true
                local ok, err = pcall(function() huds.his:ShowHUDGroup(e.group, e.p) huds.his:HideHUDGroup(e.group, e.p) end)
                q.busy = false
                if not ok then log("mission parts: ERROR " .. tostring(err)) end
            end
        end
    end
    for k, e in pairs(q.list) do
        local gone = not valid(e.p)
        if gone then e.on, e.his = false, false end      -- the mission's level went away: nothing may stay hidden in her half
        for side, h in pairs(huds) do
            if e[side] ~= e.on then
                e[side] = e.on
                q.busy = true
                local ok, err = pcall(function()
                    if e.on then h:HideHUDGroup(e.group, e.p) else h:ShowHUDGroup(e.group, gone and gw or e.p) end
                    if e.group:lower() == "finishers" then hud.partsFinish(side, gone) end
                end)
                q.busy = false
                if ok then n = n + 1 log("mission parts: " .. e.group .. (e.on and " hidden" or " shown") .. " in " .. (side == "hers" and "her" or "his") .. " half too" .. (gone and " (the mission's level is gone)" or ""))
                else log("mission parts: ERROR " .. tostring(err)) end
            end
        end
        if not e.on and not e.his and not e.hers then q.list[k] = nil end
    end
    return n
end
function hud.partsForget()      -- her HUD is new, or gone
    local q = hud.part
    for k, e in pairs(q.list) do
        e.hers = false
        if not e.on and not e.his then q.list[k] = nil end
    end
    q.new = true
end
-- v62: at the start of the game the host is taught one thing after the other (block, Revelio, ...); until then the game
-- holds it back. Hers held nothing back.
function hud.lessons()
    local v = {}
    local ok, e = pcall(function()
        for i, p in ipairs({ HL_HER(), hostPawnNow() }) do
            local c = get(p, "ContextFilterComponent")
            local g = valid(c) and c:GetGameLogicObject() or nil
            v[i] = valid(g) and g:GetReferenceToBitfieldVariable({ ElementName = FName("TutorialMechanics") }) or nil
        end
    end)
    local C = "/Script/GameLogicRuntime.GameLogicVar_Bitfield:"
    v[3], v[4] = StaticFindObject(C .. "GetCachedValue"), StaticFindObject(C .. "SetCachedValue")
    for i = 1, 4 do if not valid(v[i]) then log("lessons: part " .. i .. " was not found; nothing is held back for her " .. tostring(ok and "" or e)) return end end
    writeNativeIn(string.format("%.0f %.0f %.0f %.0f\n", addrOf(v[1]), addrOf(v[2]), addrOf(v[3]), addrOf(v[4])))
    sessionNative("hl_lessons_on")
end
-- v63: a camera pushed into its own wizard: the module leaves them out of that picture; the game's own see-through, which
-- both halves showed, stays off while there are two pictures.
hud.NEAR = -10000.0
function hud.body()
    local p = HL_HER()
    local c = get(p, "CapsuleComponent")
    if not valid(c) then log("own body: no wizard of hers yet") return end
    local l = p:K2_GetActorLocation()
    writeNativeIn(string.format("%.0f %.0f %d %d %d %d %d %.2f %.2f %.2f %.2f %.2f\n", addrOf(created), addrOf(hostController()),
        hud.offset("/Script/Engine.PlayerController", "HiddenActors"), hud.offset("/Script/Engine.Controller", "Pawn"), hud.offset("/Script/Engine.Actor", "RootComponent"),
        hud.offset("/Script/Engine.Actor", "Children"), hud.offset("/Script/Phoenix.Biped_Player", "EnableFadeSystem"), c.CapsuleHalfHeight, c.CapsuleRadius, l.X, l.Y, l.Z))
    hud.bodyOn = (sessionNative("hl_body_on") or ""):find("own body: on", 1, true) ~= nil
    hud.near = {}
end
-- v75: the white line around what a player aims at shows only in their own picture (Revelio stays for both)
function hud.lines()
    local one, more = StaticFindObject("/Script/StencilManager.LocalStencilComponent"), StaticFindObject("/Script/StencilManager.LocalStencilComponentMultiMesh")
    local names = {}
    for i, n in ipairs({ "Target", "Loot", "LootContainer", "Steal", "StealContainer" }) do names[i] = string.format("%d", FName(n):GetComparisonIndex()) end
    if not hud.bodyOn or not valid(one) or not valid(more) then log("outlines: not now") return end
    writeNativeIn(string.format("%.0f %d %.0f %d %d %s\n", addrOf(one), hud.offset("/Script/StencilManager.LocalStencilComponent", "EffectMesh"), addrOf(more),
        hud.offset("/Script/StencilManager.LocalStencilComponentMultiMesh", "EffectMeshes"), hud.offset("/Script/Engine.PlayerController", "HiddenPrimitiveComponents"), table.concat(names, " ")))
    sessionNative("hl_outline_on")
end
-- v78: each player's minimap shows the other one as an arrow, as it does its own player: light blue, turned to where they face.
-- It lies in a holder that the game turns with the map (its own list of parts that turn), so only place and facing are set here.
-- Off the map it waits at the edge, smaller, on the side where the other one is.
hud.blip = {}
hud.MAP_SIZE, hud.MAP_RIM = 282, 106
function hud.blipMake(who, m)
    local tree, his = m.WidgetTree, m.Player
    local panel = his:GetParent()
    local function new(class) local o = StaticConstructObject(StaticFindObject("/Script/UMG." .. class), tree) assert(valid(o), class) return o end
    local hold, arrow = new("CanvasPanel"), new("Image")
    local s = panel:AddChildToCanvas(hold)
    s:SetAnchors({ Minimum = { X = 0, Y = 0 }, Maximum = { X = 1, Y = 1 } })
    s:SetOffsets({ Left = 0, Top = 0, Right = 0, Bottom = 0 })
    s:SetZOrder(99)                 -- under their own arrow
    arrow:SetBrush(his.Brush)
    arrow:SetColorAndOpacity({ R = 0.05, G = 1, B = 1, b = 1, A = 1 })
    local a = hold:AddChildToCanvas(arrow)
    a:SetAnchors({ Minimum = { X = 0.5, Y = 0.5 }, Maximum = { X = 0.5, Y = 0.5 } })
    a:SetAlignment({ X = 0.5, Y = 0.5 })
    a:SetSize({ X = 28, Y = 28 })
    hold:SetVisibility(3)
    arrow:SetVisibility(3)
    hold:SetRenderTransformAngle(m.MinimapCamRotation)
    local list, frames, at = m.MapWidgetsToRotate, 0, nil
    for i = 1, #list do if addrOf(list[i]) == addrOf(m.Frame) then frames = frames + 1 if frames > 1 then at = i end end end
    list[at or #list + 1] = hold                   -- the place an earlier one left, or a new one at the end
    hud.blip[who] = { m = m, hold = hold, arrow = arrow, slot = a, at = "" }
end
-- v88: is the other one on another floor? Their arrow is see-through then ("Could the player arrow [be] transparent if they're
-- on different floors?"). In the castle each player's map knows the floor it shows; a step or two across the line between two
-- floors does not count. In dungeons and the like, what the game takes for its own icons: 3 m up or down. Outside there are no floors.
hud.CLOSED = { MinimapDungeon = true, MinimapSanctuary = true, MinimapTutorial = true }
function hud.blipFloor(maps, l)      -- the two maps shown now, the two places
    local kind, floor = {}, {}
    for i = 1, 2 do
        if not valid(maps[i]) then return false end
        local c, a = maps[i]:GetClass(), nil
        a = addrOf(c)
        if not hud.blipKinds[a] then
            hud.blipKinds[a] = "other"
            for _, k in ipairs({ "MinimapHogwarts", "MinimapDungeon", "MinimapSanctuary", "MinimapTutorial" }) do
                local want = StaticFindObject("/Script/Phoenix." .. k)
                if valid(want) and maps[i]:IsA(want) then hud.blipKinds[a] = k end
            end
        end
        kind[i] = hud.blipKinds[a]
        floor[i] = kind[i] == "MinimapHogwarts" and maps[i]:GetCurrentFloor() or 0
    end
    local up, ease = math.abs(l[1].Z - l[2].Z), hud.blipAway and 50 or 0
    if kind[1] ~= kind[2] then return up > 200 - ease or (l[1].X - l[2].X) ^ 2 + (l[1].Y - l[2].Y) ^ 2 > (1500 - 4 * ease) ^ 2 end
    if kind[1] == "MinimapHogwarts" then return floor[1] ~= floor[2] and up > 200 - ease end
    return hud.CLOSED[kind[1]] == true and up > 300 - ease
end
hud.blipKinds = {}
function hud.blips()
    if not session.joined or not hud.on or not valid(created) then return end
    local pc = { hostController(), created }
    local pawn = { hostPawnNow(), HL_HER() }
    if not valid(pc[1]) or not valid(pawn[1]) or not valid(pawn[2]) then return end
    local maps = {}
    for i = 1, 2 do maps[i] = get(get(get(get(pc[i], "MyHUD"), "HUDWidgetRef"), "Minimap"), "ActiveMiniMap") end
    hud.blipAway = hud.blipFloor(maps, { pawn[1]:K2_GetActorLocation(), pawn[2]:K2_GetActorLocation() })
    for who = 1, 2 do
        local t = hud.blip[who]
        local m = get(get(get(pc[who], "MyHUD"), "HUDWidgetRef"), "Minimap")
        if valid(m) and valid(get(m, "Player")) then
            if not t or not valid(t.m) or addrOf(t.m) ~= addrOf(m) or not valid(t.hold) or not valid(t.arrow) then hud.blipMake(who, m) t = hud.blip[who] end
            local map, there = get(m, "ActiveMiniMap"), false
            if valid(map) and get(m, "MiniMapVisible") == true then
                local a, b = {}, {}
                map:GetVisibleBounds(a, b)
                a, b = a.TL or a, b.BR or b
                local wide = (b.X or 0) - (a.X or 0)
                if wide > 1 then
                    there = true
                    local l = pawn[3 - who]:K2_GetActorLocation()
                    local x, y = (l.X - (a.X + b.X) / 2) / wide * hud.MAP_SIZE, (l.Y - (a.Y + b.Y) / 2) / wide * hud.MAP_SIZE
                    local far = math.sqrt(x * x + y * y)
                    local out = far > hud.MAP_RIM
                    if out then x, y = x / far * hud.MAP_RIM, y / far * hud.MAP_RIM end
                    local turn = pawn[3 - who]:K2_GetActorRotation().Yaw + 90
                    local now = string.format("%.1f %.1f %.0f %s", x, y, turn, tostring(out))
                    if now ~= t.at then
                        t.at = now
                        t.slot:SetPosition({ X = x, Y = y })
                        t.arrow:SetRenderTransformAngle(turn)
                        t.arrow:SetRenderScale(out and { X = 0.7, Y = 0.7 } or { X = 1, Y = 1 })
                    end
                end
            end
            if t.there ~= there then t.there = there t.hold:SetVisibility(there and 3 or 1) end
            if t.away ~= hud.blipAway then t.away = hud.blipAway t.arrow:SetRenderOpacity(t.away and 0.5 or 1) end
        end
    end
end
function hud.blipsOff()        -- alone again: hers go with her HUD, his is taken out of the game's list first
    local t = hud.blip[1]
    hud.blip = {}
    if not t or not valid(t.m) or not valid(t.hold) then return end
    local list = t.m.MapWidgetsToRotate
    for i = 1, #list do if addrOf(list[i]) == addrOf(t.hold) then list[i] = t.m.Frame end end
    t.hold:RemoveFromParent()
end
-- v77: the part that makes a wizard lean into a turn exists once in the game; player 2 gets the numbers it remembers apart
function hud.lean()
    local one, two = StaticFindObject("/Script/Phoenix.Default__AblBlendSpaceParameterGetter_BodyLean"), StaticFindObject("/Script/Phoenix.Default__AblBlendSpaceParameterGetter_BodyLean2D")
    if not valid(one) or not valid(two) then log("lean: parts not found") return end
    writeNativeIn(string.format("%.0f %.0f\n", addrOf(one), addrOf(two)))
    sessionNative("hl_lean_on")
    local begin = StaticFindObject("/Game/Gameplay/FieldGuide/Blueprints/BP_GuideSpline.BP_GuideSpline_C:StartGuidingMechanicVFX")      -- v101: the way to what is tracked
    if valid(begin) then writeNativeIn(string.format("%.0f\n", addrOf(begin))) sessionNative("hl_way_begin") else log("way: its Blueprint is not loaded; a late one may stay dark") end
end
-- v76: what one player's wizard tells everybody (going into hiding, mounting a broom, a target, a spell that fails) is not told
-- to the other player's. Fights, enemies, travel, pauses and the path to a mission are for both.
hud.BOTH = { "Combat_Begin", "Combat_Begin_Enemy", "Combat_End", "Combat_EndDelayed", "Combat_EndExtended", "EnemyDetection_Begin", "EnemyDetection_End",
    "EnemyAlert_Begin", "PlayerKilledLastEnemy", "AllEnemiesDead", "SuspendEnemies", "FinishSuspendEnemies", "ResumeEnemies", "ReleaseEnemies", "FreezeEnemies",
    "UnfreezeEnemies", "PauseGameAndSystems", "NotifyFastTravelBegun", "NotifyFastTravelFinished", "NewGame", "StartNewGame", "StartPathing", "ClearPathing" }
function hud.events()
    local t = {}
    for i, n in ipairs(hud.BOTH) do t[i] = string.format("%d", FName(n):GetComparisonIndex()) end
    writeNativeIn(#t .. " " .. table.concat(t, " ") .. " " .. FName("HermesDisplayErrorMessage"):GetComparisonIndex() .. "\n")      -- v105: the last one: a warning is for the one who does it
    sessionNative("hl_own_events_on")
end
function hud.fade(back)      -- the game's own see-through: off with two pictures, as it was with one
    local two = not back and hud.bodyOn and session.joined and hud.on and not hud.sceneOf and not hud.one
    hud.near = hud.near or {}
    for i, pc in ipairs({ created, hostController() }) do
        local m = get(pc, "PlayerCameraManager")
        if valid(m) then
            local k, e = addrOf(m), hud.near[i]
            if two and not (e and e[1] == k and e[3]) then
                hud.near[i] = { k, e and e[1] == k and e[2] or m.MinFadeCameraDistanceToAvatar, true }
                m.MinFadeCameraDistanceToAvatar = hud.NEAR
            elseif not two and e and e[1] == k and e[3] then
                m.MinFadeCameraDistanceToAvatar = e[2]
                e[3] = false
            end
        end
    end
end
-- v62: the window with a hint ("press X to ...") was drawn across both halves; it is about the host.
-- v85: the small one (which button jumps, blocks, ...) is about both. v86: hers looks the same, with the buttons of her own
-- controller. The game's window itself must not be shown twice: when the second one went away, the game began the lesson
-- anew (seen on December 29). So one is made but never shown, and what is in it is put into a plain window.
hud.size.hint, hud.size.line = 0.7, 0.9
hud.own = {}
function hud.hintGone(now)
    local q = hud.own
    local x = q.w
    hud.own = {}
    if not valid(x) then return end
    if now then x:RemoveFromParent() return end
    for i = 1, 5 do after(i * 60, function() if valid(x) then if i < 5 then x:SetRenderOpacity(1 - i / 5) else x:RemoveFromParent() end end end) end
end
function hud.hintHers(w)       -- w: the game's hint, or nil
    local q = hud.own
    if not w then
        if not q.key then return end
        if hud.sceneOf or hud.one then hud.hintGone(true)
        elseif os.clock() - q.since >= 5 then hud.hintGone() end      -- his goes as soon as he has done it, hers not at once
        return
    end
    local step, key, fixed = hud.lessonSystem.CurrentTutorialStepData, "", nil
    pcall(function()
        key = step.Body:ToString()
        local pc = step.BodyPC:ToString()
        if hud.keysHers and pc ~= "" then key = pc end
        fixed = #step.RuntimeText > 0
    end)
    if key == "" then key = w.tutorialBody.LocalizationKey:ToString() end
    if key == "" then return end
    local keys = hud.keysHers == true
    if q.key == key and q.keys == keys and valid(q.w) then
        local v = w:GetVisibility()
        if q.w:GetVisibility() ~= v then q.w:SetVisibility(v) end      -- hidden with his, under a menu for example
        return
    end
    if hud.hintBad == key then return end
    if q.key then hud.hintGone(true) q = hud.own end
    hud.hintBad = key          -- until it is up
    local lib = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    local x, own = lib:Create(created, w:GetClass(), created), lib:Create(created, StaticFindObject("/Script/UMG.UserWidget"), created)
    local tree = valid(own) and own.WidgetTree or nil
    assert(valid(x) and valid(tree) and valid(x.PopupMain), "her window was not made")
    -- v95: the game takes "nothing touched yet" for a keyboard, and right after a join that is what she has. The text's own switch
    -- asks for the pictures of a controller, whoever's turn it is.
    pcall(function() x.tutorialBody.ForceDisplayGamepadGraphics = not keys end)
    if fixed then x:SetTutorialBody(w.tutorialBody:GetText():ToString(), false)      -- a text with a number or a name in it
    else x:SetTutorialBody(key, true) end
    x.tutorialCard:SetTutorialTransparency(w.TransparencyType)
    local canvas = StaticConstructObject(StaticFindObject("/Script/UMG.CanvasPanel"), tree)
    tree.RootWidget = canvas
    local his = w.PopupMain.Slot
    local at, al = his:GetPosition(), his:GetAlignment()
    local s = canvas:AddChildToCanvas(x.PopupMain)
    s:SetAutoSize(true)
    s:SetAnchors({ Minimum = { X = al.X, Y = al.Y }, Maximum = { X = al.X, Y = al.Y } })
    s:SetAlignment({ X = al.X, Y = al.Y })
    s:SetPosition({ X = at.X, Y = at.Y })
    q.w, q.key, q.keys, q.since = own, key, keys, os.clock()
    own:AddToViewport(0)
    hud.half(own, 1, hud.size.line, 20)
    hud.hintBad = nil
    log("hint: " .. key .. " in her half too")
end
function hud.hint()
    if not valid(hud.lessonSystem) then
        if os.clock() - (hud.lessonLook or 0) < 2 then return end
        hud.lessonLook = os.clock()
        hud.lessonSystem = FindFirstOf("TutorialSystem")
        if not valid(hud.lessonSystem) then return end
    end
    local w = get(hud.lessonSystem, "CurrentTutorialScreen")
    if not valid(w) or w:IsInViewport() ~= true then hud.hinted = nil hud.hintHers(nil) return end
    local half = session.joined and hud.on and not hud.sceneOf and not hud.one
    local small = w:GetClass():GetFName():ToString():find("NonModal", 1, true) ~= nil
    hud.hintHers(half and small and w or nil)
    local k = addrOf(w) .. (half and " half" or " whole")
    if hud.hinted == k then return end
    if half then
        if not hud.half(w, 2, small and hud.size.line or hud.size.hint, small and 20 or 0) then return end      -- 20 up: clear of the subtitles
        log("half: a hint, " .. w:GetClass():GetFName():ToString())
    elseif hud.hinted then hud.unhalf(w) end
    hud.hinted = k
end
-- v62: at the start of the game the map in the corner comes later, and the game gives it to his HUD only.
hud.MAPS = { [0] = "OverlandMiniMap", "HogwartsMiniMap", "HogsmeadeMiniMap", "DungeonMiniMap", "TutorialMiniMap", "SanctuaryMiniMap", "TentsMiniMap" }
function hud.map()
    local m, on, kind = {}, {}, {}
    for i, pc in ipairs({ created, hostController() }) do
        m[i] = get(get(get(pc, "MyHUD"), "HUDWidgetRef"), "Minimap")
        if not valid(m[i]) then return end
        on[i], kind[i] = get(m[i], "MiniMapVisible") == true, 7
        local a = addrOf(get(m[i], "ActiveMiniMap"))
        for k, n in pairs(hud.MAPS) do if a ~= 0 and addrOf(get(m[i], n)) == a then kind[i] = k end end
    end
    hud.mapN = on[2] and kind[2] ~= 7 and (not on[1] or kind[1] == 7) and (hud.mapN or 0) + 1 or 0
    if hud.mapN >= 3 and (hud.mapTries or 0) < 5 then
        hud.mapN, hud.mapTries = 0, (hud.mapTries or 0) + 1
        if kind[1] == 7 then m[1]:SetMiniMapLevel(kind[2], false, true, true, true) end
        m[1]:SetLockMiniMapReveal(false)      -- hers stays locked where the game has not shown the map to her yet
        m[1]:RevealMiniMap(true, true)
        log(string.format("map: his is shown (%d), hers was not (%d, %s); shown now: %s", kind[2], kind[1], tostring(on[1]), tostring(get(m[1], "MiniMapVisible"))))
    end
    if on[2] and kind[1] == 4 and kind[2] == 4 then hud.firstMap(m[2].TutorialMiniMap, m[1].TutorialMiniMap) end
    if on[2] and kind[1] == kind[2] and (kind[1] == 5 or kind[1] == 6) then hud.twinMap(m[2][hud.MAPS[kind[1]]], m[1][hud.MAPS[kind[1]]]) end
end
-- The Room of Requirement and the tents: the game loads the picture for "the" open map alone; hers gets the same one (v107). The
-- borders come from the module.
function hud.twinMap(his, hers)
    if not valid(his) or not valid(hers) or not valid(his.MaterialDynamic) or not valid(hers.MaterialDynamic) then return end
    local n = FName("MapTexture")
    local a, b = his.MaterialDynamic:K2_GetTextureParameterValue(n), hers.MaterialDynamic:K2_GetTextureParameterValue(n)
    if not valid(a) or addrOf(a) == addrOf(b) or a:GetFName():ToString():find("Black", 1, true) then return end
    hers.MaterialDynamic:SetTextureParameterValue(n, a)
    log("map: her room's picture is his: " .. a:GetFName():ToString())
end
-- The places of the first missions have a map of their own. One made after the place was entered has no picture and the borders
-- of another place; both come from his. The numbers given here let the module find his borders and check them.
function hud.firstMap(his, hers)
    local pic = get(his, "MapTexture")
    if not valid(pic) or not valid(hers) or not valid(his.MaterialDynamic) or not valid(hers.MaterialDynamic) then return end
    local s, a, b = his:GetWorldToTextureScale(), his:GetOnScreenTextureArea(), his:GetMapMultiplier()
    local w = a.X * b.X
    if addrOf(get(hers, "MapTexture")) == addrOf(pic) and math.abs(hers:GetWorldToTextureScale().X - s.X) < 1e-6 then return end
    local k = string.format("%.0f %.0f", addrOf(pic), w)
    if hud.firstTried == k then return end
    hud.firstTried = k
    local l, p = his:GetPlayerLocation(), his.MaterialDynamic:K2_GetVectorParameterValue(FName("PlayerPosition"))
    if (l.X == 0 and l.Y == 0) or p.R <= 0 or p.R >= 1 or p.G <= 0 or p.G >= 1 then hud.firstTried = nil return end      -- not told yet, or off his map
    writeNativeIn(string.format("%.0f %.0f %.8f %.3f %.3f %.2f %.2f %.3f\n", addrOf(his), addrOf(hers), s.X, w, a.X, l.X - p.R * w, l.Y - p.G * w, b.X))
    if not (sessionNative("hl_first_map") or ""):find("hers has", 1, true) then return end
    hers.MapTexture = pic
    hers.MaterialDynamic:SetTextureParameterValue(FName("MapTexture"), pic)
    hers.MaterialDynamic:SetScalarParameterValue(FName("SquareSize"), his.MaterialDynamic:K2_GetScalarParameterValue(FName("SquareSize")))
end
function hud.wheel(w)        -- just before the game puts a window on the screen
    if not session.joined or not hud.on or hud.sceneOf or hud.one then return end
    local class = w:GetClass():GetFName():ToString()
    if class ~= "UI_BP_GadgetWheel_C" and class ~= "UI_BP_SimpleLegend_Screen_C" then return end
    local pc, s = w:GetOwningPlayer(), hud.size.wheel
    local who = valid(pc) and valid(created) and addrOf(pc) == addrOf(created) and 1 or 2
    if class ~= "UI_BP_GadgetWheel_C" then      -- v106: the line of buttons of a lock or a puzzle
        if hud.half(w, who, 1) then log("half: the line of buttons, " .. (who == 1 and "hers" or "the host's")) end
        return
    end
    if not hud.half(w, who, s) then return end
    hud.wheels = (hud.wheels or 0) + 1
    if hud.wheels <= 4 then log("half: " .. (who == 1 and "her" or "the host's") .. " item wheel") end
    hud.cursors(who, s, function() return valid(w) and w:IsInViewport() == true end)
end
function hud.spellOpens(who)        -- the game loads the menu's files first, so the menu is looked for until it is there
    if not session.joined or session.busy or not hud.on then return end
    local s, look = { who = who, t = os.clock() }, nil
    hud.spell = s
    look = function()
        if hud.spell ~= s then return end
        if not session.joined or os.clock() - s.t > 4 then hud.spell = nil log("half: the spell menu was not found; whole window") return end
        local ok, e = pcall(function()
            for _, w in ipairs(FindAllOf("UI_BP_ActionSelection_PC_C") or {}) do
                if not s.w and valid(w) and valid(get(w, "WidgetTree")) and w:IsInViewport() == true and hud.half(w, who, hud.size.spells) then s.w = w end
            end
        end)
        if not ok then hud.spell = nil log("half: spell menu ERROR " .. tostring(e)) return end
        if not s.w then after(50, look) return end
        log("half: " .. (who == 1 and "her" or "the host's") .. " spell menu")
        hud.cursors(who, hud.size.spells, function() return hud.spell == s and not s.gone end)
    end
    after(16, look)
end
function hud.spellHalf()        -- the menu that pauses the game now is a spell menu in one half
    local s = hud.spell
    if not s then return false end
    if s.w and not s.gone then
        if valid(s.w) and s.w:IsInViewport() == true then return true end
        s.gone = os.clock()
        if valid(s.w) then hud.unhalf(s.w) end      -- should the game ever use the same one again, it is as it was
    end
    if s.gone and os.clock() - s.gone > 0.5 then hud.spell = nil return false end      -- the pause ends a moment after the menu
    return true
end
-- v88: a lesson's window that stops the game ("open the map") is no menu: both halves stay, and hud.hint puts it into the
-- host's. Before, his view took the whole window with both halves' maps and spells still on it. A lesson that comes over an
-- open menu stays with the menu; with the map open the host does not drive his wizard.
function hud.lessonHalf()
    local q = hud.lesson or {}
    hud.lesson = q
    local w = valid(hud.lessonSystem) and get(hud.lessonSystem, "CurrentTutorialScreen") or nil
    local up = valid(w) and w:IsInViewport() == true and not w:GetClass():GetFName():ToString():find("NonModal", 1, true)
    local k = up and addrOf(w) or nil
    if k then
        if k ~= q.k then q.half = not hud.wasMenu or q.half == true end      -- the next one of a row follows the one before
        q.at = os.clock()
    elseif q.half and os.clock() - q.at > 0.5 then q.half = false end
    q.k = k
    if not q.half then return false end
    local p = get(hostController(), "Pawn")
    return valid(p) and get(p, "CharacterMovement") ~= nil
end
-- v108: player 2 is not in the picture during a cutscene of the host's (the user's wish); in talks, shops and everything else
-- they stay in it. The module knows which scene has the camera and what kind it is (0 none, 1 a cutscene, 2 another one). Only
-- what was visible is hidden, with what they hold and their broom, and exactly that is shown again: when the host looks through
-- his own camera again (a talk with a staged part in it stays without them to its end), when player 2 leaves, after an error.
hud.cut = {}
function hud.cutOn()
    local at = hud.offset("/Script/SceneRig.TimeRigPlayer", "TimeRig")
    if at == 0 then at = hud.offset("/Script/TimeRig.TimeRigPlayer", "TimeRig") end
    hud.cut.poll = package.loadlib(SESSION_NATIVE, "hl_cut_poll")
    writeNativeIn(at .. "\n")
    sessionNative("hl_cut_on")
end
function hud.cutShow(why)
    local list = hud.cut.list
    if not list then return end
    hud.cut.list = nil
    local n, parts = 0, 0
    for _, a in ipairs(list) do
        if valid(a[1]) and addrOf(a[1]) == a[2] and pcall(function() if a[3] then a[1]:SetHiddenInGame(false, false) else a[1]:SetActorHiddenInGame(false) end end) then n = n + 1 end
        if a[3] then parts = parts + 1 end
    end
    log(string.format("cutscene: player 2 is visible again (%d of %d, %d parts), %s", n, #list, parts, why))
end
-- A wizard does not listen to SetActorHiddenInGame (the game's own characters keep the flag off), so their parts are hidden
-- one by one; the things they carry are actors that do listen.
function hud.cutHide()
    local list = hud.cut.list
    local first = not list
    list = list or {}
    hud.cut.list = list
    local known = {}
    for _, b in ipairs(list) do known[b[2]] = true end
    local function add(o, part) local k = addrOf(o) if not known[k] then known[k] = true list[#list + 1] = { o, k, part } end end
    local function parts(a)
        for _, c in ipairs(a:K2_GetComponentsByClass(StaticFindObject("/Script/Engine.PrimitiveComponent"))) do
            local p = c:get()
            if valid(p) and get(p, "bHiddenInGame") == false and #list < 400 then p:SetHiddenInGame(true, false) add(p, true) end
        end
    end
    local function all(a)
        if not valid(a) then return end
        parts(a)
        local kids = get(a, "Children")
        for i = 1, kids and math.min(#kids, 24) or 0 do
            local k = kids[i]
            if valid(k) and get(k, "bHidden") == false then
                k:SetActorHiddenInGame(true)
                if get(k, "bHidden") == true then add(k) else parts(k) end
            end
        end
    end
    local gp = HL_HER()
    all(gp)
    local ride = valid(gp) and gp:GetAttachParentActor() or nil
    if valid(ride) and ride:IsA(StaticFindObject("/Script/Engine.Pawn")) and addrOf(ride) ~= addrOf(get(hostController(), "Pawn")) then all(ride) end      -- broom or beast
    if first then log("cutscene: player 2 is out of the picture (" .. #list .. ")") end
end
function hud.cutscene()        -- every step while both are here
    local c = hud.cut
    if not c.poll or c.off then return end
    local kind, his = select("#", c.poll(1, 2)), hud.scene(hostController())
    if his and kind == 1 and hud.sceneOf ~= 1 then
        c.n, c.done = (c.n or 0) + 1, 0
        if not c.list or c.n % 3 == 0 then hud.cutHide() end      -- again: a wand may be drawn meanwhile
    elseif c.list and not his then
        c.done = (c.done or 0) + 1                                -- two steps, like the halves: scenes can follow one another
        if c.done >= 2 then hud.cutShow("the scene is over") end
    end
end
function hud.whole(w)        -- nil both halves, 1 hers, 2 the host's
    if hud.sceneOf == w then return end
    local was = hud.sceneOf
    hud.sceneOf = w
    writeNativeIn((w or 0) .. "\n")
    sessionNative("hl_full")
    hud.single(w == 2)
    for i, pc in ipairs({ created, hostController() }) do
        if valid(pc) then
            if w then hud.place(pc, 0, 1) else hud.place(pc, i == 1 and 0.5 or 0, i == 1 and 1 or 0.5) end
            for _, r in ipairs(hud.roots(pc)) do pcall(function() r:SetRenderOpacity((w and w ~= i) and 0 or 1) end) end
        end
    end
    if w and not was then gear.opened() elseif was and not w then gear.closed(true) end      -- a shop or the hairdresser
    log("scene: " .. (w and ((w == 1 and "hers" or "the host's") .. ", the whole window") or "over, both halves") .. (was and w and " (from the other)" or ""))
end
-- The name and health bar of the enemy: the game shows it for the best target of the one player its UI knows,
-- the host. Her HUD gets her own best target, through the game's own function, with that player set to her
-- only for the call.
function hud.aim()
    local gp, gw = HL_HER(), get(get(created, "MyHUD"), "HUDWidgetRef")
    if not valid(gp) or not valid(gw) then return end
    local t = gp:GetBestLockOnActor()
    local key = valid(t) and addrOf(t) or 0
    if key == hud.aimed then return end
    if not valid(hud.ui) then hud.ui = FindFirstOf("UIManager") end
    local was = valid(hud.ui) and hud.ui:GetPlayerPawn() or nil
    if not valid(was) or addrOf(was) ~= addrOf(hostPawnNow()) then return end      -- not the host's now: try again later
    local was0 = hud.aimed == 0
    hud.aimed = key
    -- characters only: for him the game never brings the bar up for a thing one can aim at, such as a flying book page
    if key == 0 or not t:IsA(StaticFindObject("/Script/Phoenix.NPC_Character")) or StaticFindObject("/Script/Phoenix.Default__CharacterStateInfo"):AreAllies(t, gp) then
        if not was0 then gw:SetCurrentTargetActor(nil, false, false) end
        return
    end
    -- From one enemy to the next without clearing in between, as the game does for the host: cleared and set in one
    -- frame, the bar stays hidden for good when it was not fully shown yet.
    hud.ui:SetPlayerPawn(gp)
    local ok, e = pcall(function() hud.ui:TargetWidgetSetup(t) end)
    hud.ui:SetPlayerPawn(was)
    if not ok then error(e) end
end
function hud.leave(tag)
    if tag ~= "load" and valid(created) then pcall(hud.eye) end      -- never leave him looking through a camera that goes with her
    hud.eyes = {}
    hud.spell = nil
    if tag == "load" then hud.blip = {} else pcall(hud.blipsOff) end
    if hud.hinted and valid(hud.lessonSystem) and valid(get(hud.lessonSystem, "CurrentTutorialScreen")) then hud.unhalf(get(hud.lessonSystem, "CurrentTutorialScreen")) end
    hud.hinted, hud.mapN, hud.mapTries, hud.firstTried = nil, 0, 0, nil
    if tag == "load" then hud.own = {} else pcall(hud.hintGone, true) end
    hud.aimTold, hud.hintBad = nil, nil
    pcall(hud.signsOff)
    pcall(hud.tablesOff, tag == "load")
    if tag == "load" then hud.xps.copy = {} else pcall(hud.xpOff) end
    pcall(hud.layoutBack)
    pcall(hud.fade, true)
    hud.bodyOn, hud.near, hud.photoOn, hud.photoPawn = nil, nil, nil, nil
    if tag ~= "load" then pcall(hud.cutShow, "player 2 leaves") end
    hud.cut = {}
    if hud.sceneOf then pcall(hud.whole, nil) end
    hud.single(false)
    hud.partsForget()
    if not hud.on then return end
    spells.keep()
    spells.on = false
    gear.leave()
    hud.on = false
    local gone = 0
    if valid(created) then
        local mine = hud.roots(created)
        pcall(function() created:ClientSetHUD(StaticFindObject("/Script/Engine.HUD")) end)
        for _, w in ipairs(mine) do
            if valid(w) then pcall(function() w:RemoveFromParent() end) gone = gone + 1 end
        end
    end
    local back = hud.place(hostController(), 0, 1)
    -- a prompt of hers hangs on the person or chest itself and would turn into one of his
    for _, c in ipairs(all("CallOutComponent")) do
        pcall(function() local p = c:GetOwnerPlayer() if valid(p) and valid(created) and addrOf(p.PlayerController) == addrOf(created) then c:K2_DestroyComponent(c) end end)
    end
    sessionNative("hl_hud_disable")
    spells.inputsOff()
    log("hud: hers removed (" .. tag .. ", " .. gone .. " widgets), " .. back .. " of the host's back on the whole screen")
    if tag ~= "load" then after(1500, function() if not session.joined and not session.busy then hud.taskHost("she left") end end) end
    hud.rideOn, hud.rideNo = nil, nil
    after(1500, function() if not session.joined then sessionNative("hl_ride_end") sessionNative("hl_land_end") end end)
end

-- v106: what a player looks through (a lock, a brewing table, a puzzle) is theirs while they do, and does not darken the other's half
function hud.lens()
    local function at(class, n)
        local c = type(class) == "string" and StaticFindObject(class) or class
        while valid(c) do
            local off
            c:ForEachProperty(function(p) if p:GetFName():ToString() == n then off = p:GetOffset_Internal() end end)
            if off then return off end
            c = c:GetSuperStruct()
        end
        return 0
    end
    local h = get(created, "MyHUD")
    local w = get(h, "HUDWidgetRef")
    if not valid(w) then return end
    local light, glass = "/Script/GlobalLightRig.BlendableGlobalLightingComponent", "/Script/Engine.PostProcessComponent"
    writeNativeIn(string.format("%.0f %d %.0f %d %d %d %d %.0f %d %d %d %d\n", addrOf(StaticFindObject(light)), at(light, "BlendWeight"), addrOf(StaticFindObject(glass)), at(glass, "BlendWeight"), at("/Script/Engine.Actor", "BlueprintCreatedComponents"),
        at("/Script/Engine.PlayerCameraManager", "ViewTarget"), at("/Script/Engine.PlayerCameraManager", "PendingViewTarget"), addrOf(StaticFindObject("/Script/Phoenix.MapSubSystem:GetMiniMapManager")),
        at("/Script/Engine.PlayerController", "MyHUD"), at(h:GetClass(), "HUDWidgetRef"), at(w:GetClass(), "Minimap"),
        at("/Script/CameraStack.CameraStackManager", "ActiveTarget")))
    sessionNative("hl_lens_on")
end
-- v106: places where one may not ride have one state for each player. Asked again by the keeper until the game has its part ready.
hud.RIDES = { "NoMountZoneVolume", "NoDismountZoneVolume", "MountSpeedLimitVolume", "MountHeightLimitVolume" }
function hud.rides()
    if not hud.on or hud.rideOn or hud.rideNo then return end
    local t = {}
    for _, c in ipairs(hud.RIDES) do
        for _, f in ipairs({ "OnOverlapBegin", "OnOverlapEnd" }) do
            local a = addrOf(StaticFindObject("/Script/Phoenix." .. c .. ":" .. f))
            if a == 0 then hud.rideNo = true log("rides: refused, " .. c .. " has no " .. f) return end
            t[#t + 1] = string.format("%.0f", a)
        end
    end
    writeNativeIn(table.concat(t, " ") .. "\n")
    local r = sessionNative("hl_ride_on") or ""
    if r:find("rides: not yet", 1, true) then return end
    hud.rideOn = r:find("rides: ok", 1, true) ~= nil
    hud.rideNo = not hud.rideOn
    if not hud.rideOn then return end
    local gp, n = HL_HER(), 0
    for _, c in ipairs(hud.RIDES) do      -- the zones she stands in already
        for _, v in ipairs(all(c)) do
            if valid(v) and v:IsOverlappingActor(gp) then v:OnOverlapBegin(get(v, "BrushComponent"), gp, get(gp, "RootComponent"), 0, false, {}) n = n + 1 end
        end
    end
    if n > 0 then log("rides: she stands in " .. n .. " zone(s)") end
end
-- v107: the land stays under both, however far apart: a region the game switches off for "the player" is off only when it is
-- for both of them. Rollback: with her HUD part (hl_hud_disable).
function hud.land()
    local class, at = StaticFindObject("/Script/Phoenix.AvaTileRegionVolumeComponent"), {}
    if not valid(class) then log("land: refused, the game has no such places") return end
    for c, names in pairs({ AvaTileRegionVolumeComponent = { "UnloadCO_", "TilesToForceUnload" }, AvaStreamingVolumeComponentBase = { "AdditionalBoundsRadius" } }) do
        StaticFindObject("/Script/Phoenix." .. c):ForEachProperty(function(p)
            local n = p:GetFName():ToString()
            for _, k in ipairs(names) do if n == k then at[k] = p:GetOffset_Internal() end end
        end)
    end
    writeNativeIn(string.format("%.0f %d %d %d\n", addrOf(class), at.UnloadCO_ or 0, at.TilesToForceUnload or 0, at.AdditionalBoundsRadius or 0))
    sessionNative("hl_land_on")
end
-- v107: a script that waits goes on in the turn of the one who began it (an astronomy table she uses took the host's
-- controller). Rollback: with her HUD part (hl_hud_disable).
function hud.waits()
    local t = {}
    for i, n in ipairs({ "KismetSystemLibrary:Delay", "KismetSystemLibrary:RetriggerableDelay", "KismetSystemLibrary:MoveComponentTo", "TimelineComponent:Play", "TimelineComponent:PlayFromStart",
        "TimelineComponent:Reverse", "TimelineComponent:ReverseFromEnd", "KismetSystemLibrary:K2_SetTimer", "KismetSystemLibrary:K2_ClearTimer" }) do
        t[i] = string.format("%.0f", addrOf(StaticFindObject("/Script/Engine." .. n)))
    end
    writeNativeIn(table.concat(t, " ") .. "\n")
    sessionNative("hl_waits_on")
end
-- v110: a save is the host's, whoever's turn it begins in (player 2 fought in the forest, the game saved, and after a restart
-- the host stood there). Her wizard's own part of a save, magic and curses under the host's name, is left out.
-- Rollback: with her HUD part (hl_hud_disable).
function hud.saves()
    local f = StaticFindObject("/Script/Phoenix.Biped_Player:OnAboutToSaveGame")
    if not valid(f) then log("saves: refused, the wizard's own part of a save was not found") return end
    writeNativeIn(string.format("1 %.0f\n", addrOf(f)))
    sessionNative("hl_save_on")
end
-- v106: the lock closes before she goes; it gives the door its prompt back
function hud.lockOut()
    local t = valid(created) and created:GetViewTarget() or nil
    local p = get(created, "Pawn")
    if valid(p) and addrOf(p) ~= addrOf(HL_HER()) then      -- v107: at an astronomy table; it gives her wizard back
        log("session: she drives " .. name(p) .. "; it is closed first")
        return (pcall(function() p:CancelMinigame() end))
    end
    if not valid(t) or t:GetClass():GetFName():ToString() ~= "BP_AlohomoraLock_C" then return false end
    log("session: she is at a lock; it is closed first")
    return (pcall(function() t:ExitImmediately(HL_HER()) end))
end

local function sessionJoin()
    if session.busy or running or viewRunning or padSplitRunning then log("session: busy; join ignored") return end
    if session.joined and valid(created) then log("session: already joined; join ignored") return end
    session.busy = true
    onGameThread(function()
        -- Count local players on the game instance: a removed guest's controller still counts
        -- as "local" for a few seconds after RemovePlayer (seen in the first smoke test).
        local nLocal = -1
        pcall(function() nLocal = #UEHelpers.GetGameInstance().LocalPlayers end)
        local hostPc = nil
        pcall(function() hostPc = UEHelpers.GetGameplayStatics():GetPlayerController(UEHelpers.GetWorld(), 0) end)
        local hostPawn = get(hostPc, "Pawn")
        if nLocal ~= 1 or not valid(hostPawn) then
            log("session: join refused: need exactly one local player with a wizard (local players " .. tostring(nLocal) .. ")")
            session.busy = false
            return
        end
        session.hostPc = hostPc
        pc.id = (pc.id or 0) + 1
        pc.tell()
        pc.note(true)
        local before = menuManagers()
        session.hostManager = #before == 1 and before[1] or nil
        if #before ~= 1 then log("session: " .. #before .. " menu input managers before the join (expected 1)") end
        -- v37: a plain engine HUD actor for her. Her PhoenixHud would replace parts of the host's on-screen HUD
        -- (one set of widgets for the whole viewport), and take them away when she leaves. The game
        -- mode creates each new player's HUD from its HUDClass, so that is the engine's own while she
        -- is made (an empty value did not take: the property kept PhoenixHud_C).
        local gm, hudClass = nil, nil
        if session.joinFull then
            pcall(function() gm = UEHelpers.GetGameplayStatics():GetGameMode(UEHelpers.GetWorld()) end)
            hudClass = get(gm, "HUDClass")
            if valid(gm) and valid(hudClass) then
                pcall(function() gm.HUDClass = StaticFindObject("/Script/Engine.HUD") end)
                log("session: HUD class while she is created: " .. name(get(gm, "HUDClass")))
            else gm = nil log("session: no game mode HUD class; her HUD is not held back") end
        end
        local snapped = session.joinFull and snapManagers()
        created = UEHelpers.GetGameplayStatics():CreatePlayer(hostPc, 1, true)
        if snapped and valid(created) then snapBack(hostPc, created) end
        if gm then
            pcall(function() gm.HUDClass = hudClass end)
            log("session: HUD class put back: " .. name(get(gm, "HUDClass")) .. "; her HUD actor: " .. name(get(created, "MyHUD")))
        end
        if not valid(created) then log("session: join failed: CreatePlayer returned nothing") pc.note(false) session.busy = false return end
        session.joined = true
        log("session: JOIN guest " .. name(created))
        -- v35: her BeginPlay just gave her the slot; find it by her address (one hit in probes
        -- 35/36) and watch it through her setup window
        session.guestAddr = addrOf(HL_HER())
        nativeIn(session.guestAddr)
        sessionNative("hl_slot_find")
        if session.joinFull then
            -- v36: no gap. Still in the frame that created her: the host gets the slot back and
            -- her updates, events and player lookups are scoped to her.
            slotToHost("join+0", session.guestAddr)
            scopeEnable()
            zones.ready, zones.refused = false, false
            if evEnable() then ownMessages() hud.join(hudClass) end
            ownershipToHost("join+0", session.hostManager)
            if hud.on and spells.on then spells.inputs() end      -- after the line above, which removes every manager but his
        elseif session.watchJoin and watchStart("join") then after(7000, function() watchStop("join +7s") end) end
        for _, s in ipairs(HL_EVENTS and { 1, 4, 8 } or {}) do after(s * 1000, function() census("join +" .. s .. "s") end) end
        local function place(tag)
            local gp = HL_HER()
            if not valid(gp) or not valid(hostPawn) then log("session: place " .. tag .. ": pawn missing") return end
            local loc = hostPawn:K2_GetActorLocation()
            local at, how = hud.beside(gp, hostPawn, session.joinFull and 0 or 20)   -- v36: at his height, so she stands on his floor
            local ok = gp:K2_SetActorLocationAndRotation(at, hostPawn:K2_GetActorRotation(), false, {}, true)
            -- the game measures falls from these; spawned at the save point, she could "fall" thousands of units
            for _, f in ipairs({ "MaxAirHeight", "LastGroundHeight", "JumpStartHeight" }) do pcall(function() gp[f] = loc.Z end) end
            log("session: place " .. tag .. " " .. tostring(ok) .. ", " .. how)
        end
        place("+0")
        if HL_P2P and HL_P2P.active and HL_P2P.fullscreen then
            -- Tailscale P2P Full-Screen Mode: keep local player at 100% viewport and keep local controls untouched
            session.layout = false
            log("session: P2P full-screen mode (skipping splitscreen layout & dual-pad hijack)")
        else
            light.early("join, before the split")                    -- before the next lines: it writes the same file for the native part
            -- two views: the engine's LayoutPlayers instead of the game's override (native, game thread)
            pcall(function()
                local f = io.open("ue4ss/Mods/HLSplitProbe/native_in.txt", "w")
                if f then f:write(string.format("%.0f\n", UEHelpers.GetGameViewportClient():GetAddress())) f:close() end
            end)
            local r = sessionNative("hl_layout_enable")
            session.layout = r ~= nil and (r:find("enable: ok", 1, true) ~= nil or r:find("already enabled", 1, true) ~= nil)
            if not session.layout then lightOff("no split") end
            -- own pad per player
            if session.cvarOriginal == nil then session.cvarOriginal = cvarGet() end
            cvarSet(0, hostPc)
            -- v34: the PlayStation pad drives the host whatever order Steam lists the pads in
            padRoles(true)
        end
        -- v31: no focus step at join any more; it is tried separately (Ctrl+F5 / Ctrl+F6),
        -- because the user's controls stayed broken after leave in the v30 sessions.
        after(1500, function() place("+1.5s") end)
        -- v32: her BeginPlay took "the player" slot; give it back to the host
        after(1700, function()
            session.guestAddr = addrOf(HL_HER())
            if session.joinFull then return end
            if session.joinInverse then
                -- v34d (Ctrl+Alt+H): the slot stays hers from her BeginPlay on; the host gets it only
                -- during his own updates. Tests whether her first seconds need her as "the player".
                session.inverse = true
                log("slot join: left with the guest (Ctrl+Alt+H join, inverse mode from the start); holder " .. (slotWho(addrOf(get(hostController(), "Pawn")), session.guestAddr)))
            else
                slotToHost("join", session.guestAddr)
            end
        end)
        -- v34: and give it to her during her own updates (or, inverse, to the host during his)
        after(1900, function() if not session.joinFull then scopeEnable() end end)
        after(2100, function()
            session.busy = false
            if session.layout then lightOn("join") end
            log("session: join complete (" .. (session.inverse and "slot: guest by default, host in his own updates"
                or "slot: host by default, guest in her own updates") .. ")")
            session.joinInverse, session.joinFull = false, false
            pc.held(pc.id)
        end)
    end)
end

-- v64: what is loaded around each player. The game asks the volumes every player stands in: a room can say "the outside
-- is not needed", and then it is unloaded for everybody, also for a player who stands outside (the ground went away
-- under him). It has a rule for that, but only for extra "interest points": one that stands in no such room keeps the
-- outside loaded. It skips player characters, so each wizard carries a small invisible actor that is registered as one.
-- Owner: this session. Precondition: both wizards and the game's streaming manager are there. Rollback: around.off()
-- takes the registration back and removes the actors (leave, map load).
local around = { list = {} }
function around.off(tag)
    if around.people then sessionNative("hl_people_off") end
    around.people = nil
    local m, n = FindFirstOf("AvaStreamingManager"), 0
    for who, a in pairs(around.list) do
        if valid(a.actor) then
            if valid(m) then pcall(function() m:UnregisterInterestPointActor(a.actor) end) end
            if pcall(function() a.actor:K2_DestroyActor() end) then n = n + 1 end
        end
        around.list[who] = nil
    end
    if n > 0 then log("around: " .. n .. " markers removed (" .. tag .. ")") end
end
function around.put(who, pawn)
    local a = around.list[who]
    if a and a.pawn == addrOf(pawn) and valid(a.actor) then return end
    local m, class = FindFirstOf("AvaStreamingManager"), StaticFindObject("/Script/Engine.CameraActor")
    if not valid(m) or not valid(class) then return end
    if a then
        around.list[who] = nil
        if valid(a.actor) then
            pcall(function() m:UnregisterInterestPointActor(a.actor) end)
            pcall(function() a.actor:K2_DestroyActor() end)
        end
    end
    local gs, l, actor = UEHelpers.GetGameplayStatics(), pawn:K2_GetActorLocation(), nil
    local T = { Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Translation = { X = l.X, Y = l.Y, Z = l.Z }, Scale3D = { X = 1, Y = 1, Z = 1 } }
    actor = gs:BeginDeferredActorSpawnFromClass(pawn, class, T, 1, pawn)
    if not valid(actor) then return end
    gs:FinishSpawningActor(actor, T)
    around.list[who] = { actor = actor, pawn = addrOf(pawn) }
    actor:K2_AttachToActor(pawn, FName("None"), 2, 2, 2, false)     -- 2: snaps to him and moves along
    local ok = m:RegisterInterestPointActor(actor, 0.0, true, true)
    log("around: marker for " .. who .. ", registered " .. tostring(ok))
end
-- v76: rooms that take the same place. The castle has rooms the game never shows together: the trophy room stands where the
-- head of the great staircase's column is, and the staircase is unloaded for somebody in the trophy room. With two players
-- one can stand in the corridor, which needs the staircase, and the other in the trophy room: the column was there,
-- unseen, as a wall. So a wizard does not bump into a part of the castle that would not be loaded for that wizard alone:
-- one that stands in none of the volumes that ask for that part. Never the part a wizard stands on, never an outside part.
-- The game stops a walk before the body touches anything, and that look ahead knows nothing of what the body ignores. So a
-- fixed thing also stops being solid at all, as long as the other wizard is not beside it (rooms.solid).
-- Owner: this session. Precondition: both wizards are there and the part's volumes are known. Rollback: rooms.off() gives
-- every ignored thing back (leave, map load); a thing is given back as soon as it is no longer near or no longer foreign.
local rooms = { who = {}, n = 0, seen = {}, open = {} }      -- open: things that are not solid now, address -> { thing, where, whose }
function rooms.beside(w, l, far)      -- is this place that near to the thing? (two metres)
    far = far or 200
    return math.abs(l.X - w[1]) <= w[4] + far and math.abs(l.Y - w[2]) <= w[5] + far and math.abs(l.Z - w[3]) <= w[6] + far + 100
end
function rooms.solid(at)
    local t = rooms.open[at]
    rooms.open[at] = nil
    if t and valid(t.thing) then t.thing:SetActorEnableCollision(true) return 1 end
    return 0
end
function rooms.pass(who, now, other)        -- now: what is foreign and near for who; other: where the other wizard is
    for at, t in pairs(rooms.open) do
        if t.who == who and (not now[at] or rooms.beside(t.where, other)) then rooms.solid(at) end
    end
    for at, a in pairs(now) do
        if not rooms.open[at] and a.bActorEnableCollision == true then
            local root = get(a, "RootComponent")
            if valid(root) and root.Mobility == 0 then       -- fixed things only: a loose one would fall
                local o, e = {}, {}
                a:GetActorBounds(false, o, e, false)
                local where = { o.X, o.Y, o.Z, e.X, e.Y, e.Z }
                if not rooms.beside(where, other) then
                    rooms.open[at] = { thing = a, where = where, who = who }
                    a:SetActorEnableCollision(false)
                end
            end
        end
    end
end
rooms.PART = 260
function rooms.map()        -- the loaded part (its address) -> the actor that holds its volumes. v97: a quarter of a thousand at a time
    local b = rooms.build
    if not b then
        b = { list = FindAllOf("AvaStreamingVolumeComponent") or {}, at = 0, m = {}, kind = StaticFindObject("/Script/Phoenix.AvaLevelStreamingVolumeSet") }
        rooms.build = b
    end
    local m, last = b.m, math.min(#b.list, b.at + rooms.PART)
    for n = b.at + 1, last do
        local k = b.list[n]
        local s = valid(k) and k.LoadedLevel or nil
        if valid(s) and not k.bIsExterior then
            local owner = k:GetOwner()
            local set = valid(owner) and owner:GetAttachParentActor() or nil
            if valid(set) and set:IsA(b.kind) then
                local info = { set = set, comp = k, more = 0, name = s:GetWorldAssetPackageFName():ToString():match("([%w_]+)$") or "?" }
                if valid(s.LoadedLevel) then m[addrOf(s.LoadedLevel)] = info end
                local deps = k.LoadedDependentLevels
                for i = 1, #deps do
                    local d = deps[i]
                    if valid(d) and valid(d.LoadedLevel) then
                        m[addrOf(d.LoadedLevel)] = { set = set, comp = k, more = k.DependentLevelAdditionalBoundsRadius, name = d:GetWorldAssetPackageFName():ToString():match("([%w_]+)$") or "?" }
                    end
                end
            end
        end
    end
    b.at = last
    if last >= #b.list then rooms.levels, rooms.at, rooms.build = m, rooms.n, nil end
end
function rooms.boxes(info)
    if info.boxes then return info.boxes end
    local list, kids = {}, {}
    info.set:GetAttachedActors(kids, true)
    for i = 1, #kids do
        local a = kids[i]
        if type(a) == "userdata" and a.get then a = a:get() end
        if valid(a) then
            local o, e = {}, {}
            a:GetActorBounds(false, o, e, false)
            list[#list + 1] = { o.X, o.Y, o.Z, e.X, e.Y, e.Z }
        end
    end
    info.boxes = list
    return list
end
function rooms.foreign(info, l)     -- would this part be loaded for somebody who stands here alone? Only a clear no counts
    if not valid(info.set) or not valid(info.comp) or info.comp.bForcedState then return false end
    local list, more = rooms.boxes(info), 100 + info.more + info.comp.AdditionalBoundsRadius
    for _, b in ipairs(list) do
        if math.abs(l.X - b[1]) <= b[4] + more and math.abs(l.Y - b[2]) <= b[5] + more and math.abs(l.Z - b[3]) <= b[6] + more then return false end
    end
    return #list > 0
end
function rooms.tick(who, pawn, other)
    local r = rooms.who[who]
    if not r or r.pawn ~= addrOf(pawn) then r = { pawn = addrOf(pawn), wizard = pawn, list = {} } rooms.who[who] = r end
    local ksl, class = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary"), StaticFindObject("/Script/Engine.Actor")
    local body = get(pawn, "CapsuleComponent")
    if not valid(body) or not valid(ksl) or not valid(class) then return end
    local l, v, near, now = pawn:K2_GetActorLocation(), pawn:GetVelocity(), {}, {}
    local reach = 300 + 0.4 * (v.X * v.X + v.Y * v.Y + v.Z * v.Z) ^ 0.5
    ksl:SphereOverlapActors(pawn, { X = l.X, Y = l.Y, Z = l.Z }, reach, { 0, 1 }, class, {}, near)     -- fixed and moving things
    local base = pawn.BasedMovement
    local ground, stands = type(base) == "userdata" and base.MovementBase or nil, 0
    if valid(ground) and valid(ground:GetOwner()) then stands = addrOf(ground:GetOwner():GetOuter()) end
    local answer, all = {}, {}
    for i = 1, #near do
        local a = near[i]
        all[#all + 1] = type(a) == "userdata" and a.get and a:get() or a
    end
    for _, t in pairs(rooms.open) do       -- what is not solid is not found
        if t.who == who and rooms.beside(t.where, l, reach) then all[#all + 1] = t.thing end
    end
    for _, a in ipairs(all) do
        if valid(a) then
            local level = addrOf(a:GetOuter())
            if level ~= stands then
                local info = rooms.levels[level]
                if info and answer[level] == nil then answer[level] = rooms.foreign(info, l) end
                if info and answer[level] and not a:IsA("/Script/Engine.TriggerBase") and not a:IsA("/Script/Engine.Volume") then now[addrOf(a)] = a end
            end
        end
    end
    for at, a in pairs(r.list) do
        if not now[at] then
            r.list[at] = nil
            if valid(a) then body:IgnoreActorWhenMoving(a, false) end
        end
    end
    for at, a in pairs(now) do
        if not r.list[at] then
            r.list[at] = a
            body:IgnoreActorWhenMoving(a, true)
            local info = rooms.levels[addrOf(a:GetOuter())]
            local word = who .. " " .. info.name
            if not rooms.seen[word] then
                rooms.seen[word] = true
                log("rooms: " .. who .. " is not held up by " .. info.name .. " (" .. a:GetFName():ToString() .. "), which is loaded for the other player only")
            end
        end
    end
    rooms.pass(who, now, other)
end
function rooms.off(tag)
    local n = 0
    for at in pairs(rooms.open) do
        local ok, one = pcall(rooms.solid, at)
        n = n + (ok and one or 0)
    end
    rooms.open = {}
    for who, r in pairs(rooms.who) do
        local body = valid(r.wizard) and get(r.wizard, "CapsuleComponent") or nil
        for _, a in pairs(r.list) do
            if valid(body) and valid(a) and pcall(function() body:IgnoreActorWhenMoving(a, false) end) then n = n + 1 end
        end
        rooms.who[who] = nil
    end
    rooms.levels, rooms.build, rooms.seen = nil, nil, {}
    if n > 0 then log("rooms: " .. n .. " things given back (" .. tag .. ")") end
end
-- v115: a dry stone wall one could walk through (the user, January 1, player 2 at a camp). Not the distance to the host and not the
-- mod: in the game's own files the collision of two of these wall pieces, F and G, ends after 100 of their 400 units (read in
-- the running game, build 26707981: their collision mesh goes from 1 to 99, that of their twin E from 0 to 400), so three
-- quarters of every such piece are air, for the host alone as well; 45 pieces of the map use them. E has the same size,
-- shape and material, so the collision mesh of F and G is exchanged for that of E (hl_walls_on, which says why only the mesh).
-- Done once, before a world is loaded: a wall takes its collision when its piece of the map comes in. Nothing of the game's
-- files is changed.
-- Owner: this function, one time for each start of the game. Precondition: the three are there, each has its own collision made of its
-- triangles, and they are equally long; the native part looks at the meshes. Else nothing is touched. Rollback: rooms.wallsBack()
-- (a piece of the map that comes in later has the old one again). The game drops what nobody uses and would read F and G from
-- its files again, so two small objects of ours, which it may not drop, hold them.
rooms.walls = { tries = 0, MOST = 600, KEPT = 0x40000000, DIR = "/Game/Environment/Overland_Common/Objects/RockWall/Static_Meshes/SM_OL_StoneWall_" }
function rooms.wallHold(name, mesh)
    local path = "/Engine/Transient"
    local o = StaticFindObject(path .. "." .. name)
    if not valid(o) then o = StaticConstructObject(StaticFindObject("/Script/Engine.StaticMeshComponent"), StaticFindObject(path), FName(name), 0, rooms.walls.KEPT) end
    if not valid(o) or not o:HasAnyInternalFlags(rooms.walls.KEPT) then error("nothing holds " .. name) end
    o.StaticMesh = mesh
    if addrOf(o.StaticMesh) ~= addrOf(mesh) then error(name .. " does not hold it") end
end
-- UE4SS's own LoadAsset does not find these at the title screen; the game's LoadAsset_Blocking does (11 ms for one piece).
function rooms.wallPiece(path)
    local m = StaticFindObject(path)
    if valid(m) then return m end
    local ksl = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    local soft = ksl:Conv_SoftObjPathToSoftObjRef({ AssetPathName = ksl:MakeSoftObjectPath(path).AssetPathName, SubPathString = "" })
    ksl:LoadAsset_Blocking(soft)
    m = StaticFindObject(path)
    return valid(m) and m or nil
end
function rooms.wallFix()           -- nothing said and not done: the game cannot load them yet
    local w = rooms.walls
    w.tries = w.tries + 1
    local m, set, long, at = {}, {}, {}, {}
    for i, k in ipairs({ "E", "F", "G" }) do
        m[k] = rooms.wallPiece(w.DIR .. k .. ".SM_OL_StoneWall_" .. k)
        if not m[k] then
            if w.tries == w.MOST then log("walls: left as they are, piece " .. k .. " cannot be loaded") end
            return
        end
        set[k] = m[k].BodySetup
        if not valid(set[k]) or set[k].CollisionTraceFlag ~= 3 then error("piece " .. k .. " has another kind of collision") end
        if addrOf(set[k]:GetOuter()) ~= addrOf(m[k]) then error("the collision of " .. k .. " is not its own") end
        local b = m[k]:GetBoundingBox()
        long[k] = b.Max.X - b.Min.X
        if math.abs(long[k] - long.E) > 40 then error("piece " .. k .. " has another size") end
        at[i] = string.format("%d", addrOf(set[k]))
    end
    rooms.wallHold("HLWallF", m.F)
    rooms.wallHold("HLWallG", m.G)
    writeNativeIn(table.concat(at, " "))
    local said = tostring(sessionNative("hl_walls_on"))
    if not said:find("walls: ok, 2 of 2", 1, true) then error(said) end
    w.done = true
    log("walls: pieces F and G of the dry stone wall are solid in their whole length")
end
function rooms.wallsBack() rooms.walls.done = nil rooms.walls.tries = rooms.walls.MOST return sessionNative("hl_walls_off") end
function rooms.both(hp, gp)
    rooms.n = rooms.n + 1
    while not rooms.levels do rooms.map() end
    if rooms.build or rooms.n - rooms.at >= 5 then rooms.map() end       -- every two seconds: parts come and go
    local h, g = hp:K2_GetActorLocation(), gp:K2_GetActorLocation()
    rooms.tick("the host", hp, g)
    rooms.tick("player 2", gp, h)
end
local function sessionLeave()
    if session.busy then log("session: busy; leave ignored") return end
    session.busy = true
    onGameThread(function()
        local hostPc = nil
        pcall(function() hostPc = UEHelpers.GetGameplayStatics():GetPlayerController(UEHelpers.GetWorld(), 0) end)
        -- v33: after a hot reload the new script has no record of a guest that still exists.
        -- Adopt her: the game instance has two local players and controller 1 is hers.
        if not valid(created) then
            local nLocal = -1
            pcall(function() nLocal = #UEHelpers.GetGameInstance().LocalPlayers end)
            if nLocal == 2 then
                pcall(function() created = UEHelpers.GetGameplayStatics():GetPlayerController(UEHelpers.GetWorld(), 1) end)
                if valid(created) then
                    log("session: adopted an existing guest (after a reload?) " .. name(created))
                    session.layout = true   -- hl_layout_disable is a no-op if the layout was not switched
                    if session.cvarOriginal == nil and cvarGet() == 0 then
                        session.cvarOriginal = 1   -- the game's own value on this build (probes 31 and 34)
                        log("session: pad variable is 0 with no record; restoring the game's value 1")
                    end
                end
            end
        end
        -- v34: stop the tick scope first (always; idempotent), then the pad roles
        around.off("leave")
        rooms.off("leave")
        lightOff("leave")
        hud.leave("leave")
        if session.ev then evDisable("leave") end
        scopeDisable("leave")
        session.inverse = false
        if pads.auto and not session.want then      -- alone again: what was chosen before, and who plays is seen by use
            local o = pads.own or {}
            pads.auto, pads.own, pads.kinds, pads.keys, pads.pick = nil, nil, nil, o.keys, o.pick
            hud.keysHers = pads.keys == "guest"
        end
        padRoles(false)
        if session.cvarOriginal ~= nil then cvarSet(session.cvarOriginal, hostPc) session.cvarOriginal = nil end
        local guestAddr = session.guestAddr or addrOf(HL_HER())
        local zok, zt = pcall(zones.shown)
        if valid(created) then removeCreated() else log("session: no live guest to remove") created = nil end
        -- v63: at once, before the game goes on. It stood empty for 0.4 s, and a character walking along with "the player"
        -- read it in that time and crashed the game.
        local sok, se = pcall(slotToHost, "leave", guestAddr)
        if not sok then log("slot leave: ERROR " .. tostring(se)) end
        if zok then pcall(zones.putBack, zt) else log("zones: ERROR " .. tostring(zt)) end
        session.joined = false
        -- v32: removing her empties "the player" slot; give it back to the host (checked twice,
        -- in case the game clears it after the first check)
        after(300, function() slotToHost("leave+0.3s", guestAddr) end)
        after(2500, function()
            if session.joined then return end   -- a new join already owns the slot handling
            slotToHost("leave+2.5s", guestAddr)
            if session.guestAddr == guestAddr then session.guestAddr = nil end
        end)
        after(800, function()
            slotToHost("leave+0.8s", guestAddr)
            if session.layout then sessionNative("hl_layout_disable") session.layout = false end
            session.busy = false
            log("session: LEAVE complete")
        end)
    end)
end
-- v39: the keeper. Runs four times a second while a guest is wanted (from a join until an
-- explicit leave) and does what the game does for its single player only:
--   travel: she is brought next to the host when he has travelled (his position jumped)
--   fall:   the same when she has been falling for 6 s, which is out of the world
--   far:    nothing. Until v106 she was brought back at 150 m; the user, December 30: "You can remove it". They may be
--           anywhere; the menu brings her next to him at any distance (keep.asked)
--   menu:   the InUI flag is set on whoever opened the pause menu and cleared on whoever closed
--           it; if hers is left on after the menu is gone, she cannot move, jump or cast
--   death:  the game-over screen is a delayed call of the dead wizard's own state tree
--           (BTS_Biped_TopLevel, TimeDeadBeforeDialog, then health < 1). The delay is raised on
--           HER copy only; after 4 s down she is revived next to the host with the game's own
--           steps: SetOwnerResurrected, out of the ragdoll, the RespawnFromDeath action. She has half of her
--           own maximum health then (user decision, December 24); her potions stay as they are
--   load:   she steps out before a map load and joins again when the host is back in control
local keep = { on = false, APART = 15000 }        -- APART: farther than this they are apart on purpose
-- v55: raises a Lua error when there is nothing to ask. A method on an empty object crashes the game, pcall or not.
local function flagsOf(pawn)
    local c = get(pawn, "ContextFilterComponent")
    if not valid(c) then error("no input flags") end
    local g = c:GetGameLogicObject()
    if not valid(g) then error("no input flags yet") end
    return g
end
local IN_UI = { ElementName = FName("InUI") }
-- v48: her broom, potions, plants, wand and spells are actors of their own, and the game never removes a player, so
-- they stay behind. The timers of an item then look for her tool belt a second later and crash the game. Her belt puts
-- its active tool away and the items go before her, while the belt is still there; the wand and its spells right after.
function herThings.before()
    local gp, items, item = HL_HER(), 0, StaticFindObject("/Script/Phoenix.InventoryItemTool")
    herThings.list = {}
    if not valid(gp) then return end
    for _, k in ipairs({ "InventoryToolSetComponent", "ToolSetComponent" }) do pcall(function() gp[k]:ClearActiveTool() end) end
    for _, t in ipairs(all("Tool")) do
        local o, hers = t, false
        for _ = 1, 4 do
            o = valid(o) and o:GetOwner() or nil
            if not valid(o) then break end
            if addrOf(o) == addrOf(gp) then hers = true break end
        end
        if hers and t:IsA(item) then
            t:K2_DestroyActor()
            items = items + 1
        elseif hers then herThings.list[#herThings.list + 1] = t end
    end
    for _, k in ipairs(hud.RINGS) do local a = get(created, k[1]) if valid(a) then herThings.list[#herThings.list + 1] = a end end
    log("remove: " .. items .. " of her items put away")
end
function herThings.after()
    local n = 0
    for _, t in ipairs(herThings.list or {}) do if valid(t) and pcall(function() t:K2_DestroyActor() end) then n = n + 1 end end
    log("remove: her wand and spells: " .. n .. " of " .. #(herThings.list or {}) .. " removed")
    herThings.list = nil
end
-- v74: a spell of hers that is still at work ends first, as if she had let go. Without that, a thing she was holding up with
-- Wingardium stayed in the air for good.
function herThings.letGo()
    local gp, n = HL_HER(), 0
    if not valid(gp) then return false end
    for _, t in ipairs(all("SpellTool")) do
        local wand = t:GetOwner()
        local who = valid(wand) and wand:GetOwner() or nil
        if valid(who) and addrOf(who) == addrOf(gp) and t:IsStarted_K2() and not t:IsStopped() then
            log("spells: " .. t:GetClass():GetFName():ToString() .. " ends before she leaves")
            t:ForceStop()
            n = n + 1
        end
    end
    return n > 0
end
-- v48: on a broom (or any other ride) she is attached to it. Removed or moved like that, she leaves a rider's state
-- behind and the game crashes on it a moment later, so she gets off first, the way fast travel does it.
local function getOff(why)
    local gp = HL_HER()
    local ride = nil
    pcall(function() ride = gp:GetAttachParentActor() end)
    if not valid(gp) or not valid(ride) then return false end
    local what = name(ride)
    local ok, r = pcall(function() return all("FastTravelManager")[1]:ActorDismount(gp) end)
    log("ride: she gets off " .. what .. " (" .. why .. "): " .. tostring(r))
    return ok and r == true
end
local function bringGuest(tag)
    local gp, hp = HL_HER(), hostPawnNow()
    if not valid(gp) or not valid(hp) then log("keeper: " .. tag .. ": a wizard is missing") return false end
    local loc = hp:K2_GetActorLocation()
    getOff(tag)
    pcall(function() get(gp, "CharacterMovement"):StopMovementImmediately() end)
    local at, how = hud.beside(gp, hp)
    local ok = gp:K2_SetActorLocationAndRotation(at, hp:K2_GetActorRotation(), false, {}, true)
    for _, f in ipairs({ "MaxAirHeight", "LastGroundHeight", "JumpStartHeight" }) do pcall(function() gp[f] = loc.Z end) end
    log("keeper: " .. tag .. ": brought next to the host " .. tostring(ok) .. ", " .. how)
    return true
end
-- v46: the game loads the world for one place only. After a long trip the host's ground is never
-- loaded while she is still at the old place, and he falls through the world. So she goes with him
-- at once and hangs in the air beside him, as the game holds him, until he stands.
local function carryGuest()
    local gp, hp = HL_HER(), hostPawnNow()
    if not valid(gp) or not valid(hp) then return end
    local h, g = hp:K2_GetActorLocation(), gp:K2_GetActorLocation()
    local dx, dy, dz = h.X - g.X, h.Y - g.Y, h.Z - g.Z
    local m = get(gp, "CharacterMovement")
    if not keep.carried then local why = keep.follow == true and "travel" or tostring(keep.follow) log("keeper: " .. why .. ": carrying her along") getOff(why) end
    keep.carried = true
    pcall(function() m:StopMovementImmediately() if get(m, "MovementMode") ~= 5 then m:SetMovementMode(5, 0) end end)
    if dx * dx + dy * dy + dz * dz > 400 * 400 then gp:K2_SetActorLocation({ X = h.X + 150.0, Y = h.Y, Z = h.Z }, false, {}, true) end
end
-- v93: where one goes, both go. A secret door, a portal or a trip takes only the one who used it. When he is taken along she
-- has always followed; now he follows her too (before, she was brought back to him).
-- The game's own teleport is noticed when a script calls it (keep.watch); everything else by a jump nobody can fly or run.
-- He comes when he is free: no scene, menu, trip or pause.
keep.JUMP, keep.SCENE_JUMP, keep.WAIT = 3000, 1500, 240
function keep.apart(a, b) return ((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2 + (a.Z - b.Z) ^ 2) ^ 0.5 end
function keep.sent(how, from, to)
    local hp = hostPawnNow()
    if not session.joined or not valid(hp) then return end
    local h = hp:K2_GetActorLocation()
    local before, now, by = keep.apart(from, h), keep.apart(to, h), keep.apart(from, to)
    if now < 500 or (by < keep.JUMP and now < before + 200) then keep.went = nil return end       -- to him, or a small one not away from him
    log(string.format("keeper: %s took her %.0f m on, %.0f m from him: he follows", how, by / 100, now / 100))
    keep.went, keep.after = { n = 0, ok = 0, to = { X = to.X, Y = to.Y, Z = to.Z } }, nil
end
-- She stands there: he is put beside her. She does not (the game holds her in the air until the ground is there, and it
-- loads far places for him only): he goes to where she was sent, and from there on it is a trip like any other.
function keep.bringHost(to)
    local gp, hp = HL_HER(), hostPawnNow()
    if not valid(gp) or not valid(hp) then return end
    local ride = nil
    pcall(function() ride = hp:GetAttachParentActor() end)
    if valid(ride) then pcall(function() all("FastTravelManager")[1]:ActorDismount(hp) end) end
    pcall(function() get(hp, "CharacterMovement"):StopMovementImmediately() end)
    local rot, at, how = gp:K2_GetActorRotation(), to, "where she was sent"
    if not to then at, how = hud.beside(hp, gp) end
    -- the way the doors do it: the game holds him until the ground is there
    keep.mine = true
    local ok, r = pcall(function() return hp:K2_TeleportTo(at, rot) end)
    keep.mine = nil
    if not ok or r ~= true then hp:K2_SetActorLocationAndRotation(at, rot, false, {}, true) end
    for _, f in ipairs({ "MaxAirHeight", "LastGroundHeight", "JumpStartHeight" }) do pcall(function() hp[f] = at.Z end) end
    local l = hp:K2_GetActorLocation()
    keep.last, keep.old1, keep.old2, hud.moved = { X = l.X, Y = l.Y, Z = l.Z }, nil, nil, true      -- no trip of his
    if to then keep.follow, keep.ground = "her way", 0 end
    pcall(function() hostController().PlayerCameraManager:StartCameraFade(1.0, 0.0, 0.8, { R = 0, G = 0, B = 0, A = 1 }, false, false) end)
    log("keeper: the host follows her: " .. (ok and r == true and "teleported" or "moved, " .. tostring(r)) .. ", " .. how)
end
function keep.goes(gp, hp, free, dead)       -- every step while both are here
    local g, p, now = gp:K2_GetActorLocation(), keep.her, os.clock()
    if keep.follow or keep.carried or hud.moved or dead or gear.ac then        -- moved by the mod, or she is brought anyway
        keep.her, keep.before, keep.went, hud.moved = nil, nil, nil, nil
        return
    end
    if p and (keep.air or 0) == 0 and keep.apart(p, g) > keep.JUMP + 6000 * (now - p.t) then keep.sent("the game", p, g) end
    -- a scene of hers: where she stood before it and where it leaves her (in one of his she may walk about)
    if hud.sceneOf == 1 then keep.before = keep.before or p
    elseif keep.before then
        local b = keep.before
        keep.before = nil
        if not hud.sceneOf and not keep.went and keep.apart(b, g) > keep.SCENE_JUMP then keep.sent("a scene", b, g) end
    end
    keep.her = { X = g.X, Y = g.Y, Z = g.Z, t = now }
    local w = keep.went
    if not w then return end
    keep.after = nil
    local m, h, ride = get(get(gp, "CharacterMovement"), "MovementMode"), get(get(hp, "CharacterMovement"), "MovementMode"), nil
    pcall(function() ride = hp:GetAttachParentActor() end)
    if not free then w.ok, w.no = 0, 0 return end
    w.n = w.n + 1
    if h == 1 or h == 4 or valid(ride) then
        if (m == 1 or m == 4) and valid(get(gp, "InputComponent")) then w.ok, w.no = w.ok + 1, 0 else w.ok, w.no = 0, (w.no or 0) + 1 end
        if w.ok >= 2 then
            keep.went = nil
            if keep.apart(g, hp:K2_GetActorLocation()) > 500 then keep.bringHost() end
            return
        elseif w.no >= 4 then keep.went = nil keep.bringHost(w.to) return end
    end
    if w.n >= keep.WAIT then keep.went = nil log("keeper: the host could not follow her") end
end
function keep.watch()        -- the game's own teleport, asked for by a script of the game
    if keep.watched then return end
    keep.watched = true
    for _, f in ipairs({ "/Script/Engine.Actor:K2_TeleportTo", "/Script/Phoenix.Biped_Player:SafeTeleportTo" }) do
        local ok, e = pcall(RegisterHook, f, function(self)
            keep.from = nil
            if keep.mine or not session.joined then return end
            pcall(function()
                local a, g, h = self:get(), HL_HER(), hostPawnNow()
                if not valid(a) then return end
                local k = addrOf(a)
                -- not one who is falling: the game puts them back on the ground
                if ((valid(g) and k == addrOf(g)) or (valid(h) and k == addrOf(h))) and get(get(a, "CharacterMovement"), "MovementMode") ~= 3 then
                    keep.from = a:K2_GetActorLocation()
                end
            end)
        end, function(self)
            local from = keep.from
            keep.from = nil
            if not from then return end
            local good, err = pcall(function()
                local a, g = self:get(), HL_HER()
                if not valid(a) or not valid(g) then return end
                local to = a:K2_GetActorLocation()
                if keep.apart(from, to) < 500 then return end
                if addrOf(a) == addrOf(g) then
                    keep.sent("a teleport", from, to)
                    keep.her, keep.before = nil, nil
                elseif not hud.sceneOf and not keep.went and keep.apart(to, g:K2_GetActorLocation()) > 500 then
                    keep.follow, keep.ground = "teleport", 0         -- after a scene the rule for scenes brings her
                end
            end)
            if not good and not keep.watchSaid then keep.watchSaid = true log("keeper: teleport: ERROR " .. tostring(err)) end
        end)
        if not ok then log("keeper: " .. f:match("[^:]+$") .. " is not watched: " .. tostring(e)) end
    end
end
-- on his feet (1) or swimming (4): the world is there for him
local function settled(hp)
    local m = get(get(hp, "CharacterMovement"), "MovementMode")
    return m == 1 or m == 4
end
local function setDown()
    if not keep.carried then return end
    keep.carried = false
    -- She falls the last bit: beside a swimmer the game's own water check then makes her swim, and on the ground she lands.
    -- (v54: set down standing, one taken off her broom in the air never landed; her state stayed "Fall", no walking, no jump.)
    local gp = HL_HER()
    pcall(function()
        local l = gp:K2_GetActorLocation()
        gp:K2_SetActorLocation({ X = l.X, Y = l.Y, Z = l.Z + 15 }, true, {}, false)
        get(gp, "CharacterMovement"):SetMovementMode(3, 0)
    end)
end
local function treeOf(pawn)
    for _, t in ipairs(all("BTS_Biped_TopLevel_C")) do
        local o = nil
        pcall(function() o = t:GetActorOwner() end)
        if valid(o) and addrOf(o) == addrOf(pawn) then return t end
    end
end
-- The game's own steps give her everything back; down to half, never up: she may have been hit again already.
function keep.half(try)
    local gp = HL_HER()
    if not session.joined or not valid(gp) then return end
    if gp:IsDead() then
        if try < 4 then after(1000, function() keep.half(try + 1) end) else log("keeper: half health: still down, left alone") end
        return
    end
    local info = gp:GetObjectStateInfo()
    if not valid(info) then log("keeper: half health: no health to set") return end
    local max, now = info:GetMaxHealth(), info:GetHealth()
    if type(max) ~= "number" or type(now) ~= "number" or max < 2 then log("keeper: half health: refused, " .. tostring(now) .. " of " .. tostring(max)) return end
    if now > max / 2 then info:SetHealth(max / 2, true) end
    log(string.format("keeper: half health: %.0f of %.0f -> %.0f", now, max, info:GetHealth()))
end
local function reviveGuest()
    local gp = HL_HER()
    local rag = get(gp, "RagdollControlComponent")
    local r = {}
    local function step(n, fn) local ok, e = pcall(fn) r[#r + 1] = n .. " " .. (ok and "ok" or tostring(e)) end
    step("resurrected", function() rag:SetOwnerResurrected() end)
    step("ragdoll off", function() if rag:IsFullRagdoll() then rag:ForcePopOutOfRagdollImmediately() end end)
    step("respawn", function()
        StaticFindObject("/Script/BTCustomRuntime.Default__BTCustomComponent"):BroadcastAction_Actor(gp, { ActionName = FName("RespawnFromDeath") }, 0, {}, true)
    end)
    log("keeper: revive: " .. table.concat(r, ", "))
    bringGuest("revive")
    after(1500, function()
        if not session.joined or not valid(created) then return end
        local m = get(HL_HER(), "CharacterMovement")
        if get(m, "MovementMode") == 0 then pcall(function() m:SetMovementMode(1, 0) end) end
        log("keeper: revived: movement mode " .. tostring(get(m, "MovementMode")) .. ", dead " .. tostring(HL_HER():IsDead()))
        keep.half(1)
    end)
end
local function keeperTick()
    keep.n = (keep.n or 0) + 1
    local travelling = false
    pcall(function() travelling = all("FastTravelManager")[1]:IsFastTravelling() end)
    if not session.joined then
        keep.her, keep.before, keep.went = nil, nil, nil
        -- wanted but not here: after a load, once the host stands in the world again
        if session.busy then keep.ready = 0 return end
        local hpc, ready = nil, false
        pcall(function()
            hpc = UEHelpers.GetGameplayStatics():GetPlayerController(UEHelpers.GetWorld(), 0)
            local hp = get(hpc, "Pawn")
            local scene = hud.scene(hpc)
            if scene then keep.scened = true end
            ready = valid(hp) and settled(hp) and valid(treeOf(hp))
                and flagsOf(hp):GetBoolVariable(IN_UI) == false and not travelling
                and not scene
        end)
        keep.ready = ready and (keep.ready or 0) + 1 or 0
        -- v88: often the next scene follows a few seconds after one. She came in such a gap, the next one began while she was
        -- being set up, and its close pictures of him flickered between two cameras.
        if keep.ready >= (keep.scened and 24 or 12) then
            keep.ready, keep.scened = 0, nil
            log("keeper: the host is back in control; joining the guest again")
            session.joinFull, session.joinInverse = true, false
            keep.rejoin()
        end
        return
    end
    if session.busy or not valid(created) then keep.last, keep.her, keep.before, keep.went = nil, nil, nil, nil return end
    if not zones.ready and not zones.refused then
        local zok, ze = pcall(zones.on)
        if not zok then zones.refused = true log("zones: ERROR " .. tostring(ze)) end
    end
    local gp, hp = HL_HER(), hostPawnNow()
    if not valid(gp) or not valid(hp) then return end
    if keep.n % 4 == 2 then
        around.put("the host", hp) around.put("player 2", gp)
        if around.people == nil and around.list["player 2"] then   -- students and small shows go by the nearer player
            around.people = (sessionNative("hl_people_on") or ""):find("people: on", 1, true) ~= nil
        end
    end
    if keep.n % 4 == 0 and hud.on and not hud.rideOn and not hud.rideNo then
        local dok, de = pcall(hud.rides)
        if not dok then hud.rideNo = true log("rides: ERROR " .. tostring(de)) end
    end
    if not rooms.refused then
        local rok, re = pcall(rooms.both, hp, gp)
        if not rok then rooms.refused = true log("rooms: ERROR " .. tostring(re)) rooms.off("error") end
    end
    if hud.on and (hud.part.new or keep.n % 4 == 1) then
        local pok, pe = pcall(hud.partsApply)
        if not pok and not hud.part.said then hud.part.said = true log("mission parts: ERROR " .. tostring(pe)) end
    end
    if keep.n % 4 == 3 and hud.on then
        if hud.ringed then local rok, re = pcall(hud.rings) if not rok then hud.ringed = false log("rings: ERROR " .. tostring(re)) end end
        if hud.grown then local lok, le = pcall(gear.level) if not lok and hud.lvlErr ~= tostring(le) then hud.lvlErr = tostring(le) log("grow: ERROR " .. hud.lvlErr) end end
    end
    -- travel
    local l = hp:K2_GetActorLocation()
    if keep.last then
        local dx, dy, dz = l.X - keep.last.X, l.Y - keep.last.Y, l.Z - keep.last.Z
        if dx * dx + dy * dy + dz * dz > 3000 * 3000 then keep.follow = true end
    end
    keep.last = { X = l.X, Y = l.Y, Z = l.Z }
    if keep.follow then
        keep.ground = (not travelling and settled(hp)) and (keep.ground or 0) + 1 or 0
        if keep.ground >= 2 then
            local why = keep.follow == true and "travel" or keep.follow
            keep.follow, keep.ground = false, 0
            bringGuest(why) setDown()
            if why == "her way" then keep.held = 9 end       -- the ground is there: she is let go in a moment
        else carryGuest() end
    end
    -- menu
    local paused, gui, hui = true, false, false
    pcall(function()
        paused = UEHelpers.GetGameplayStatics():IsGamePaused(UEHelpers.GetWorld())
        gui, hui = flagsOf(gp):GetBoolVariable(IN_UI), flagsOf(hp):GetBoolVariable(IN_UI)
    end)
    keep.stuck = (gui and not hui and not paused and hud.sceneOf ~= 1) and (keep.stuck or 0) + 1 or 0      -- v106: at a table of hers it is on for a reason
    if keep.stuck >= 3 then
        keep.stuck = 0
        local ok = pcall(function() flagsOf(gp):SetBoolVariable(IN_UI, false) end)
        log("keeper: her menu flag was left on; cleared " .. tostring(ok))
    end
    -- death
    if keep.n % 4 == 1 then
        local t = treeOf(gp)
        local d = get(t, "TimeDeadBeforeDialog")
        if valid(t) and type(d) == "number" and d < 100000 then
            pcall(function() t.TimeDeadBeforeDialog = 1000000.0 end)
            log("keeper: her game-over delay " .. tostring(d) .. " -> " .. tostring(get(t, "TimeDeadBeforeDialog")))
        end
    end
    local dead = false
    pcall(function() dead = gp:IsDead() end)
    if not dead then keep.dead = nil
    else
        keep.dead = (keep.dead or 0) + 1
        if keep.dead == 1 then log("keeper: she is down") end
        if keep.dead == 16 then reviveGuest() end
    end
    keep.goes(gp, hp, not paused and not travelling and not hud.sceneOf and not hui and not gui, dead)
    if hud.moved then l = hp:K2_GetActorLocation() end      -- he has just gone to her
    local g = gp:K2_GetActorLocation()
    -- v104: asked for in the menu, at any distance; she comes when he is free and has something under his feet (he may be
    -- flying). She goes the way of a trip, which also takes her off a broom and sets her down
    if keep.asked then
        if os.clock() - keep.asked > 120 then keep.asked = nil log("keeper: asked for, but he did not land")
        elseif not dead and not keep.went and not paused and not travelling and not keep.follow and not hud.sceneOf and not hui and settled(hp) then
            keep.asked, keep.ground, keep.follow = nil, 0, "asked for"
        end
    end
    -- v62: after a scene he may stand somewhere else, behind a door that has closed: she is brought along when she is not
    -- near. Where he did not move (a talk, a shop) only when she is out of sight anyway, and not when they are far apart: she
    -- is somewhere else on purpose.
    local function apart(a, b) return ((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2 + (a.Z - b.Z) ^ 2) ^ 0.5 end
    if hud.sceneOf and hud.sceneOf ~= 1 then keep.scene, keep.after = keep.scene or keep.old2 or keep.last, nil      -- v106: a scene or table of her own leaves her where she is
    elseif keep.scene then keep.after, keep.scene = { at = keep.scene, n = 0 }, nil end
    if keep.n % 4 == 0 and not keep.scene then keep.old2, keep.old1 = keep.old1, keep.last end      -- where he was a second or two ago
    local s = not keep.went and keep.after or nil
    if s then
        s.n = s.n + 1
        if not dead and not paused and not travelling and not keep.follow and not hui and settled(hp) then
            local moved, off = apart(l, s.at), apart(l, g)
            if off > (moved > 300 and 500 or 3000) and (moved > 300 or off <= keep.APART) then
                keep.after, keep.ground, keep.follow = nil, 0, "after a scene"
                log(string.format("keeper: a scene took him %.0f m on; she is %.0f m away", moved / 100, off / 100))
            end
        end
        if s.n >= 16 then keep.after = nil end
    end
    -- fallen out of the world: 6 s in the air on end, and the host on his feet. Far from him (900 m is still fine,
    -- 1,500 m is not) the game has no ground for her.
    local air = not dead and not paused and not keep.follow and get(get(gp, "CharacterMovement"), "MovementMode") == 3
    keep.air = air and (keep.air or 0) + 1 or 0
    -- v78: a teleport of the game itself holds a wizard until the ground is there (no weight, no input) and then lets go of
    -- the host only. 3 s like that with the host on his feet: she is let go too.
    local held = not dead and not paused and not keep.follow and not hud.sceneOf and addrOf(gp) == session.guestAddr and not valid(get(gp, "InputComponent"))
    keep.held = held and (keep.held or 0) + 1 or 0
    if keep.held >= 12 and settled(hp) then
        keep.held = -20
        local gm, w = get(gp, "CharacterMovement"), get(get(hp, "CharacterMovement"), "GravityScale")
        local was = get(gm, "GravityScale")
        if was == 0 and (w or 0) > 0 then gm.GravityScale = w end
        created:ClientRestart(gp)
        log("keeper: the game still held her (weight " .. tostring(was) .. "): let go, input " .. (valid(get(gp, "InputComponent")) and "back" or "MISSING"))
    end
    if keep.air >= 24 and settled(hp) then keep.air = 0 bringGuest("she kept falling") end
end
local function keeperStart()
    session.want = true
    if keep.on then return end
    keep.on = true
    keep.last, keep.follow, keep.ready, keep.stuck, keep.dead, keep.carried, keep.asked = nil, false, 0, 0, nil, false, nil
    keep.scene, keep.after, keep.old1, keep.old2 = nil, nil, nil, nil
    keep.her, keep.before, keep.went, keep.mine, hud.moved = nil, nil, nil, nil, nil
    keep.watch()
    local function loop()
        if not session.want then keep.on = false log("keeper: stopped") return end
        local ok, e = pcall(keeperTick)
        if not ok and keep.err ~= tostring(e) then keep.err = tostring(e) log("keeper: ERROR " .. keep.err) end
        after(250, loop)
    end
    after(250, loop)
    log("keeper: started")
end
keep.rejoin = function() sessionJoin() end
-- A map load destroys both wizards; the module must not point at them by then.
pcall(function()
    RegisterLoadMapPreHook(function()
        local ok, e = pcall(function()
            session.hostWiz = nil
            if not session.joined then return end
            log("keeper: map load; the guest steps out first")
            around.off("load")
            rooms.off("load")
            lightOff("load")
            hud.leave("load")
            if session.ev then evDisable("load") end
            scopeDisable("load")
            padRoles(false)
            if session.cvarOriginal ~= nil then cvarSet(session.cvarOriginal, hostController()) session.cvarOriginal = nil end
            if valid(created) then removeCreated() end
            created = nil
            if session.layout then sessionNative("hl_layout_disable") session.layout = false end
            session.joined, session.busy, session.hostPc, session.guestAddr = false, false, nil, nil
            keep.last, keep.ready = nil, 0
        end)
        if not ok then log("keeper: map load: ERROR " .. tostring(e)) end
    end)
end)

local sessionHooks = {}
local function requestJoin()
    if sessionHooks.beforeJoin and not session.joined then sessionHooks.beforeJoin() end
    if not session.joined and not session.busy then session.joinFull = true keeperStart() end
    sessionJoin()
end
local function requestLeave(try, off)
    session.want = false
    if session.busy and (try or 0) < 20 then after(500, function() requestLeave((try or 0) + 1, off) end) return end
    if spells.waiting and not session.joined then      -- a trip chosen on the map took her away meanwhile
        spells.waiting = nil
        log("session: she is away already; not coming back")
        return
    end
    -- Her spell menu writes the set it shows when it closes: it has to close while it is still hers. And with the map open
    -- (v55) his controller drives a map camera; when she left then, his own camera never came back.
    gear.acClose("she leaves")
    if session.joined and (spells.menuOpen() or hud.wasMenu) then
        if not spells.waiting then spells.waiting = true log("session: a menu is open; she leaves when it closes") end
        after(300, function() requestLeave(try, off) end)
        return
    end
    spells.waiting = nil
    if session.joined and (off or 0) < 3 and getOff("leave") then after(900, function() requestLeave(try, (off or 0) + 1) end) return end
    if session.joined and (off or 0) < 4 and herThings.letGo() then after(700, function() requestLeave(try, 4) end) return end
    if session.joined and (off or 0) < 5 and hud.lockOut() then after(2600, function() requestLeave(try, 5) end) return end
    sessionLeave()
    if sessionHooks.afterLeave then sessionHooks.afterLeave() end
end
RegisterKeyBind(Key.G, { ModifierKey.CONTROL }, requestJoin)
-- v34d: Ctrl+Alt+H joins with the slot left to her from the start (inverse mode)
RegisterKeyBind(Key.H, { ModifierKey.CONTROL }, function()
    if session.joined or session.busy then log("session: Ctrl+Alt+H join ignored (joined or busy)") return end
    if sessionHooks.beforeJoin then sessionHooks.beforeJoin() end
    session.joinInverse = true
    sessionJoin()
end)
RegisterKeyBind(Key.L, { ModifierKey.CONTROL }, function() onGameThread(function() requestLeave() end) end)
-- v45: her Start button. A press on the guest's pad joins her; held for 2 s it makes her leave.
-- The native pad watcher does the timing (hl_btn_poll answers with the number of values it
-- returns). A press while the host is in a menu or a loading screen is kept: the keeper joins
-- her once he is back in control. At the title screen (no wizard) it is ignored.
local function hostInControl(air)       -- air (v106): also on a broom, a mount or in a jump
    local ok, r = pcall(function()
        local hp = hostPawnNow()
        return valid(hp) and (air or settled(hp))
            and flagsOf(hp):GetBoolVariable(IN_UI) == false
            and not UEHelpers.GetGameplayStatics():IsGamePaused(UEHelpers.GetWorld())
            and not hud.scene(hostController())
    end)
    return ok and r == true
end
-- Her own character (v59): the game's character creator on the whole window, driven by her pad, while the world waits.
-- The game keeps it as a small level (a stage with lights, cameras and a stand-in) whose own script opens the creator. It is
-- made for a new game, so the module first leaves out the calls that would start one or write into the host's save
-- (hl_script_edit: all of them are found or nothing is changed). What she chooses goes into her own table only.
gear.STAGE = "/Game/Levels/UI/Intro_AvatarCreator_Studio"
function gear.cuts()
    local W = "/Game/UI/Menus/CharacterCreator/UI_BP_AvatarCreator.UI_BP_AvatarCreator_C:"
    local F = "/Game/UI/Menus/CharacterCreator/UI_BP_CharCreator_Finalize.UI_BP_CharCreator_Finalize_C:ExecuteUbergraph_UI_BP_CharCreator_Finalize"
    local M, t = W .. "ExecuteUbergraph_UI_BP_AvatarCreator", {}
    for _, c in ipairs({        -- 1 leave the call out, 2 end the function after it, 3 nothing of the function; how often it is there
        { 1, M, "PhoenixGameInstance:NewGame", 1 }, { 1, M, "PhoenixGameInstance:SetPlayingFromFrontend", 1 },
        { 1, M, "PhoenixGameInstance:StartNewGame", 1 }, { 1, M, "AvaAudioGameplayStatics:AddStateToStack", 2 },
        { 1, W .. "InitializePresetMaps", "AvatarPresetsManager:SaveAvatarLook", 1 },
        { 2, W .. "FinalizeCharacter", "AvatarPresetsManager:SaveAvatarLook", 1 },
        { 1, F, "AvaAudioGameplayStatics:SetPlayerGenderVoice", 6 }, { 1, F, "Biped_Player:SetPlayerGenderPronoun", 4 },
        -- v102: the last page. The voice is tried once hers is known (gear.acRead); a controller writes on the mod's own page of letters
        { 3, F:gsub(":.*", ":Play Dialogue Sample"), "AvaAudioGameplayStatics:PostDialogueEventByReference", 1 },
        { 1, "/Game/UI/Common/Buttons/UI_BP_InputButton.UI_BP_InputButton_C:ExecuteUbergraph_UI_BP_InputButton", "UIManager:ShowFloatingGamepadTextInput", 1 } }) do
        local a, b = StaticFindObject(c[2]), StaticFindObject("/Script/Phoenix." .. c[3])
        if not valid(a) or not valid(b) then return nil, c[2]:match("[^:]+$") .. " / " .. c[3] .. " not found" end
        t[#t + 1] = string.format("%d %.0f %.0f %d", c[1], addrOf(a), addrOf(b), c[4])
    end
    return table.concat(t, "\n") .. "\n"
end
function gear.pads(hers)
    hud.padsHers = hers
    writeNativeIn(hers and "1\n" or "0\n")
    sessionNative("hl_menu_pads")
end
-- The game's own pause also silences every voice. While the last page is there only the world stands still, so that the
-- voice she chooses is heard (both within one frame: the world does not go on in between).
function gear.acPause(on, voices)
    local ac = gear.ac
    if (ac.still or false) == (on and not voices) and (ac.quiet or false) == (on and voices or false) then return end
    if ac.still then ac.ui:RequestGameAndSystemPause(false, FName("HLCreator"), false) end
    if ac.quiet and not (on and voices) then UEHelpers.GetGameplayStatics():SetGamePaused(UEHelpers.GetWorld(), false) end
    ac.still, ac.quiet = on and not voices, on and voices or false
    if ac.still then ac.ui:RequestGameAndSystemPause(true, FName("HLCreator"), false) end
    if ac.quiet then UEHelpers.GetGameplayStatics():SetGamePaused(UEHelpers.GetWorld(), true) end
end
gear.UP = 100000             -- how far above the host the stage stands: 1 km. At 200 m something over the castle hall lit it white
function gear.acOpen()
    if gear.ac then return false end
    local on = gear.on and hud.on and session.joined and not session.busy and not hud.wasMenu and not hud.sceneOf
    local gp, hpc, ui = HL_HER(), hostController(), on and FindFirstOf("UIManager") or nil
    if not valid(gp) or not valid(ui) or not hostInControl() then
        log("creator: not now")
        return false
    end
    local cam = hud.eyes[2] and hud.eyes[2][2]
    local ac = { ui = ui, step = "load", t = os.clock(), view = valid(cam) and cam or hpc:GetViewTarget(), rig = ui.DefaultGenderRig,
        back = ui:CanBackOutOfAvatarCreator(), full = hpc.bShouldPerformFullTickWhenPaused, lights = {}, hud = {} }
    gear.ac = ac
    gear.pads(true)
    gear.acPause(true)
    ui:FadeOut(0.2)
    local at, out = hostPawnNow():K2_GetActorLocation(), {}
    ac.level = StaticFindObject("/Script/Engine.Default__LevelStreamingDynamic"):LoadLevelInstance(UEHelpers.GetWorld(), gear.STAGE,
        { X = at.X, Y = at.Y, Z = at.Z + gear.UP }, { Pitch = 0, Yaw = 0, Roll = 0 }, out, "")
    if not valid(ac.level) then gear.acClose("the stage is not in this game") return false end
    ac.level:SetShouldBeVisible(false)
    log("creator: opening")
    return true
end
function gear.stage()        -- the stage is loaded but not shown yet
    local ac = gear.ac
    local cuts, why = gear.cuts()
    if not cuts then return why end
    writeNativeIn(cuts)
    if not (sessionNative("hl_script_edit") or ""):find("script: ok", 1, true) then return "its scripts are not the known ones" end
    ac.cut = true
    -- the world's sun, sky and fog reach the stage too
    for _, c in ipairs({ "DirectionalLightComponent", "SkyLightComponent", "ExponentialHeightFogComponent", "SkyAtmosphereComponent", "VolumetricCloudComponent" }) do
        for _, o in ipairs(all(c)) do
            local n = name(o)
            if o.bVisible == true and n:find("PersistentLevel", 1, true) and not n:find("Intro_AvatarCreator", 1, true) then
                ac.lights[#ac.lights + 1] = o
                o:SetVisibility(false, false)
            end
        end
    end
    -- the picture's brightness does not adapt while the game is paused: a fixed value instead, chosen by eye
    for _, o in ipairs(all("PostProcessVolume")) do
        if name(o):find("Intro_AvatarCreator", 1, true) then
            local s = o.Settings
            s.bOverride_AutoExposureMethod, s.AutoExposureMethod = true, 2
            s.bOverride_AutoExposureApplyPhysicalCameraExposure, s.AutoExposureApplyPhysicalCameraExposure = true, false
            s.bOverride_AutoExposureBias, s.AutoExposureBias = true, 4.4
        end
    end
    local head = gear.list("SELECT PresetName FROM HLGuestLook WHERE PresetType = 'HEADSTYLE'")[1] or ""
    ac.ui.DefaultGenderRig = head:find("Female", 1, true) and 1 or 0
    ac.ui:SetCanBackOutOfAvatarCreator(true)
    hostController().bShouldPerformFullTickWhenPaused = true
    ac.level:SetShouldBeVisible(true)
    ac.step, ac.t = "open", os.clock()
end
function gear.page(class)    -- a page of this creator, once it is there
    for _, o in ipairs(all(class)) do if name(o):find(name(gear.ac.w):match("([^%.:]+)$"), 1, true) then return o end end
end
-- what is not hers to choose here: glasses are things in the collection, the rest belongs to a new game of the host
function gear.trim()
    local ac = gear.ac
    if not ac.face then
        local p = gear.page("UI_BP_CharCreator_Face_C")
        if p and valid(p.GlassesText) then
            local box, on = p.GlassesText:GetParent(), false
            for i = 0, box:GetChildrenCount() - 1 do
                local c = box:GetChildAt(i)
                on = on or addrOf(c) == addrOf(p.GlassesText)
                if on then c:SetVisibility(1) end
            end
            ac.face = true
        end
    end
    if not ac.last then
        local p = gear.page("UI_BP_CharCreator_Finalize_C")
        if p and valid(p.VoiceText) then      -- v102: voice, name and dormitory are hers to choose; the difficulty is the host's
            local box, on, a, b = p.VoiceText:GetParent(), false, addrOf(p.VoicePitchSlider), addrOf(p.DifficultyDescText:GetParent())
            for i = 0, box:GetChildrenCount() - 1 do      -- between the pitch and the name
                local c = box:GetChildAt(i)
                if on then c:SetVisibility(1) end
                on = (on or addrOf(c) == a) and addrOf(c) ~= b
            end
            ac.last = p
        end
    end
    local at = ac.last ~= nil and ac.w.pageIndex == 5 and not ac.w.isLetterShowing
    if at and not ac.at then gear.acFill(ac.w, ac.last) end
    if at ~= (ac.at or false) then gear.acPause(true, at) end
    ac.at = at
    if at then gear.acRead(ac.w, ac.last) end
end
function gear.acMisc(name, value) gear.op("UPDATE HLGuestMisc SET DataValue = '" .. value .. "' WHERE DataName = '" .. name .. "'") end
function gear.acField(p, i) return p[i == 1 and "firstName" or "lastName"].inputText end
function gear.acFill(w, p)      -- the last page appears: what she has now (another body on the first page has its own voice and dormitory)
    local ac = gear.ac
    if not ac.filled then
        ac.filled = true
        local a, b = (gear.called or "\t"):match("^(.-)\t(.*)$")
        for i, s in ipairs({ a, b }) do if s ~= "" then gear.acField(p, i):SetText(FText(s)) end end
    end
    p:ToggleVoiceSelection(w.GenderVoice)
    p.WitchButton:SetIsSelected(w.GenderPronoun == 1)
    p.WizardButton:SetIsSelected(w.GenderPronoun ~= 1)
    p.VoicePitchSlider:SetSliderVals(-2, 2, 1, w.CurrentVoicePitch)
    ac.tone, ac.high, ac.names = nil, nil, nil
end
function gear.acRead(w, p)      -- every 100 ms while it is there
    local ac = gear.ac
    local a, b = gear.acField(p, 1):GetText():ToString(), gear.acField(p, 2):GetText():ToString()
    -- The page wants both names. None at all is fine for her, she is "Player 2" then: the page gets two it does not show.
    local names = a == "" and b == "" and { "Player", "Two" } or { a, b }
    if ac.names ~= names[1] .. "\t" .. names[2] then
        ac.names = names[1] .. "\t" .. names[2]
        if p.FirstNameText:ToString() ~= names[1] then p.FirstNameText = names[1] end
        if p.LastNameText:ToString() ~= names[2] then p.LastNameText = names[2] end
        w:FirstNameChanged(p, names[1])
        w:LastNameChanged(p, names[2])
    end
    local tone, high = w.GenderVoice, w.CurrentVoicePitch
    if tone ~= ac.tone or high ~= ac.high then
        ac.sample = ac.tone and os.clock() + 0.15 or nil      -- heard when she has chosen, not when the page appears
        ac.tone, ac.high = tone, high
        gear.acMisc("GenderVoice", tone == 1 and "Female" or "Male")
        gear.audio():SetPlayerVoicePitch(high, false)
    elseif ac.sample and os.clock() > ac.sample then
        ac.sample = nil
        local who = FindFirstOf("UIDummyActor")
        if valid(who) then StaticFindObject("/Script/Phoenix.Default__AvaAudioGameplayStatics"):PostDialogueEventByReference({ EventID = "VO_Avatar_VoiceSelection" }, who, false, 32) end
    end
    ac.chose = { a = a, b = b, tone = tone == 1 and "Female" or "Male", dorm = w.GenderPronoun == 1 and "Witch" or "Wizard", high = high }
    if w:IsAnimationPlaying(w.avatarCreated) or w:IsAnimationPlaying(w.fadeToIntro) then ac.done = true end
    -- a field chosen with a controller: the page of letters. Chosen with the mouse, the keyboard writes into it.
    local at = nil
    for i = 1, 2 do if gear.acField(p, i):HasKeyboardFocus() then at = i end end
    if at and not ac.typing and not ac.done and ac.ui:GetLastUsedInputDevice() == 2 then gear.acLetters(at, a, b) end
    ac.typing = at ~= nil
end
function gear.acTick()     -- every 100 ms while it is open
    local ac = gear.ac
    local ago = os.clock() - ac.t
    for _, pc in ipairs({ created, hostController() }) do
        for _, r in ipairs(hud.roots(pc)) do      -- hidden, not faded: the badges on the map ignore the opacity
            local v, a = r.Visibility, addrOf(r)      -- the HUD itself answers 1 after a 2, so only its first answer is kept
            if v ~= 1 and v ~= 2 then ac.hud[a] = ac.hud[a] or v r:SetVisibility(2) end
        end
    end
    if ac.step == "load" then
        if ac.level:IsLevelLoaded() then
            local why = gear.stage()
            if why then gear.acClose(why) end
        elseif ago > 20 then gear.acClose("the stage did not load") end
        return
    end
    if ac.step == "open" then
        local s = ac.level:GetLevelScriptActor()
        local w = valid(s) and s.AvatarCreatorUI or nil
        if valid(w) then
            ac.w = w
            if not ac.skipped then w:SetRenderOpacity(0) end
            if not ac.skipped and w.isLetterShowing and w.InitialLoadComplete and w.FirstTabIconsLoaded and not w.WaitingOnPresetLoad then
                ac.skipped = w:BlueprintOnUMGInputAction(62, 0) == true      -- the letter's own button: on to the creator
            elseif ac.skipped and not w.inTransition and not w.CharacterModel.CustomizableCharacter:IsLoading() then
                local n = 0                                                  -- she starts from who she is now
                for _, l in ipairs(gear.list("SELECT PresetType || ' ' || PresetName FROM HLGuestLook")) do
                    local t, p = l:match("^(%S+) (%S+)$")
                    local k = t and gear.types()[t:upper()]
                    if k then w:OnPresetSelected(k, p) n = n + 1 end
                end
                w.CurrentFemaleFullbody, w.CurrentMaleFullbody = FName("None"), FName("None")      -- nobody of the list is her
                w:UpdateChildPages(true)
                local row = {}
                for _, l in ipairs(gear.list("SELECT DataName || ' ' || DataValue FROM HLGuestMisc")) do local k, v = l:match("^(%S+) (%S+)$") if k then row[k] = v end end
                ac.voice, ac.his = row.GenderVoice, gear.audio():GetPlayerVoicePitch()
                w.GenderVoice = (gear.tone or gear.face and row.GenderRig or row.GenderVoice) == "Female" and 1 or 0
                w.GenderPronoun = (gear.dorm or row.GenderPronoun) == "Witch" and 1 or 0
                w.CurrentVoicePitch = gear.high or ac.his
                w:SetRenderOpacity(1)
                ac.step = "on"
                log(string.format("creator: open after %.1f s, from her %d looks", ago, n))
            end
        end
        if ac.step == "open" and ago > 30 then gear.acClose("it did not open") end
        return
    end
    if not valid(ac.w) or not ac.w:IsInViewport() then gear.acClose() return end
    gear.trim()
end
function gear.acClose(why)   -- over: chosen, backed out, or (why) it did not work; everything as it was
    local ac = gear.ac
    if not ac then return end
    local function try(what, f) local ok, e = pcall(f) if not ok then log("creator: " .. what .. ": ERROR " .. tostring(e)) end end
    try("pause", function() gear.acPause(false) end)
    gear.ac = nil
    local hpc = hostController()
    try("window", function() if valid(ac.w) and ac.w:IsInViewport() then ac.w:RemoveFromParent() end end)
    try("voice", function()
        if ac.his then gear.audio():SetPlayerVoicePitch(ac.his, false) end
        if ac.voice then gear.acMisc("GenderVoice", ac.voice) end
        local c = ac.done and not why and ac.chose
        if not c then return end
        gear.call(c.a, c.b)              -- (kept in the file and put on her when the game notices that the menu is closed, gear.closed)
        gear.tone, gear.dorm, gear.high = c.tone, c.dorm, c.high
        gear.made = true                 -- (her own wizard is who she is from now on, gear.closed)
        if not gear.face then gear.acMisc("GenderVoice", c.tone) end
        gear.acMisc("GenderPronoun", c.dorm)
        gear.sing()
        if session.joined then hud.voices() end
        log("creator: her voice " .. c.tone .. " " .. c.high .. ", " .. c.dorm .. ", " .. (gear.called and "a name of her own" or "no name"))
    end)
    try("scripts", function() if ac.cut then sessionNative("hl_script_back") end end)
    try("lights", function() for _, o in ipairs(ac.lights) do if valid(o) then o:SetVisibility(true, false) end end end)
    try("camera", function() if valid(ac.view) then hpc:SetViewTargetWithBlend(ac.view, 0.0, 0, 0.0, false) end end)
    try("cursor", function() ac.ui:ShowVirtualCursor(hpc, false, { X = 0.5, Y = 0.5 }, "None") end)
    try("start values", function()
        ac.ui.DefaultGenderRig = ac.rig
        ac.ui:SetCanBackOutOfAvatarCreator(ac.back)
        hpc.bShouldPerformFullTickWhenPaused = ac.full
    end)
    try("stage", function()
        if valid(ac.level) then
            ac.level:SetShouldBeVisible(false)
            ac.level:SetShouldBeLoaded(false)
            ac.level:SetIsRequestingUnloadAndRemoval(true)
        end
    end)
    try("hud", function() for _, pc in ipairs({ created, hpc }) do if valid(pc) then for _, r in ipairs(hud.roots(pc)) do local v = ac.hud[addrOf(r)] if v then r:SetVisibility(v) end end end end end)
    try("fade", function() ac.ui:FadeIn(0.5) end)
    log("creator: closed" .. (why and (", " .. why) or ""))
end
-- by hand: opens it, or closes it without a change
-- (the way to it is the menu; Ctrl+F1 stays for tests)
RegisterKeyBind(Key.F1, { ModifierKey.CONTROL }, function() onGameThread(function() if gear.ac then gear.acClose("by hand") else gear.acOpen() end end) end)
-- v74: the mod's own menu, for each player in their own half: opened by holding both sticks in for a second, or with F1 by
-- whoever has the keyboard. Alone there is one, driven by everything. The native side reads the buttons (hl_menu_poll) and
-- keeps them from the game while the menu is open. Players here: 1 the host, 2 the guest.
local menu = { on = {}, HITS = { 50, 75, 100 }, FILE = "ue4ss/Mods/HLSplitProbe/options.txt", hits = 50, turns = false, mine = {}, share = 100 }
menu.NAMES = { [1] = "Steam Controller", [2] = "Xbox controller", [3] = "Xbox controller", [5] = "PlayStation 4 controller", [10] = "Switch Pro controller",
    [12] = "PlayStation 3 controller", [13] = "PlayStation 5 controller", [14] = "Steam Deck" }
function menu.load()
    local f = io.open(menu.FILE, "r")
    if not f then return end
    local o = {}
    for l in f:lines() do local k, v = l:match("^(%w+)=(%w+)") if k then o[k] = v end end
    f:close()
    for _, h in ipairs(menu.HITS) do if tonumber(o.hits) == h then menu.hits = h end end
    menu.turns = o.turns == "yes"
    if o.safe == "yes" then pc.safe = true end
    if o.keys == "host" or o.keys == "guest" then pads.keys = o.keys end
end
function menu.save()
    local f = io.open(menu.FILE, "w")
    if f then f:write(string.format("hits=%d\nturns=%s\nkeys=%s\nsafe=%s\n", menu.hits, menu.turns and "yes" or "no", not pads.auto and pads.keys or "none", pc.safe and "yes" or "no")) f:close() end
end
-- what there is to choose from, and who has what: { his, hers }, a slot 0 to 3 or "keys"
-- (the names in the game's language, or with "log" the plain English ones)
function menu.devices(plain)
    local function say(n) local make = n:match("^(.+) controller$") return plain and n or make and HL_TR("%s controller"):format(make) or HL_TR(n) end
    local t = { (nativeQuiet("hl_pads_list") and nativeLast() or ""):match("pad list: (%d) (%d) (%d) (%d) his (%-?%d) hers (%-?%d)") }
    local list, kind = {}, {}
    for _, p in ipairs(pads.steam or {}) do if p.slot >= 0 then kind[p.slot] = p.type end end
    local names, same = {}, {}
    for i = 0, 3 do
        if t[i + 1] == "1" then
            list[#list + 1] = i
            names[i] = say(menu.NAMES[kind[i] or 0] or "Controller")
            same[names[i]] = (same[names[i]] or 0) + 1
        end
    end
    for i, n in pairs(names) do if same[n] > 1 or n == say("Controller") then names[i] = n .. " " .. (i + 1) end end
    list[#list + 1], names.keys = "keys", say("Keyboard and mouse")
    local function has(n) n = tonumber(n) return names[n] and n or nil end
    local now = { pads.keys == "host" and "keys" or has(t[5]), pads.keys == "guest" and "keys" or has(t[6]) }
    if (tonumber(t[5]) or -1) < 0 then now = { pads.keys == "host" and "keys" or list[1], pads.keys == "guest" and "keys" or pads.keys == "host" and names[list[1]] and list[1] ~= "keys" and list[1] or nil } end
    return list, names, now
end
function pads.who()        -- who plays, whose Start asked, what opened the menu: a slot, "keys" or nil
    local p, a, o = (nativeQuiet("hl_pads_who") and nativeLast() or ""):match("pads who: plays (%-?%d+) asks (%-?%d+) opened (%-?%d+)")
    local function dev(n) n = tonumber(n) return n == 4 and "keys" or n and n >= 0 and n or nil end
    return dev(p), dev(a), dev(o)
end
function pads.take(his, hers)      -- v77: for this time together (until player 2 leaves): who has what, a slot or "keys"
    if not pads.auto then pads.own = { keys = pads.keys, pick = pads.pick } end
    pads.auto, pads.kinds = true, nil
    pads.keys = his == "keys" and "host" or hers == "keys" and "guest" or nil
    pads.pick = { his ~= "keys" and his or nil, hers ~= "keys" and hers or nil }
    hud.keysHers = pads.keys == "guest"
    local _, names = menu.devices("log")
    log("pads: player 1 has " .. tostring(names[his] or his) .. ", player 2 " .. tostring(names[hers] or hers))
end
function menu.give(who, what)      -- the other player gets what this one had, if they wanted the same thing
    local _, names, now = menu.devices("log")
    local other = 3 - who
    if now[who] == what then return end
    if now[other] == what then now[other] = now[who] end
    if now[other] == nil then now[other] = now[who] end
    now[who] = what
    if now[1] == nil then now[1] = "keys" end
    pads.keys = now[1] == "keys" and "host" or now[2] == "keys" and "guest" or nil
    pads.pick = { now[1] ~= "keys" and now[1] or nil, now[2] ~= "keys" and now[2] or nil }
    pads.auto, pads.own, pads.kinds = nil, nil, nil
    menu.save()
    padRoles(session.joined)
    hud.keysHers = pads.keys == "guest"
    if session.joined then writeNativeIn(hud.keysHers and "0\n" or "1\n") sessionNative("hl_devices_kb") end
    log("menu: player 1 has " .. tostring(names[now[1]] or "nothing yet") .. ", player 2 " .. tostring(names[now[2]] or "nothing yet"))
end
function menu.rows(who)
    local two, m = session.joined, menu.on[who]
    local list, names, now = menu.devices()
    local rows = {}
    if not two then      -- v77: whoever opened this keeps what they hold; player 2 gets something else, a controller if there is one
        local function free(d) return names[d] and d ~= m.from end
        if not names[m.add] then
            m.add = nil
            for _, d in ipairs(list) do if m.add == nil and free(d) then m.add = d end end
        end
        local n = 0
        for i, d in ipairs(list) do if d == m.add then n = i end end
        rows[1] = { HL_TR("Add player 2"), m.add == nil and HL_TR("needs a controller") or names[m.add], both = m.add ~= nil,
            turn = #list > 1 and function(d) m.add = list[(math.max(n, d < 0 and 1 or 0) + d - 1) % #list + 1] end or nil,
            go = m.add ~= nil and function()
                local his, plays = m.from, pads.who()
                if his == m.add or not names[his] then his = plays end
                if his == m.add or not names[his] then his = nil for _, d in ipairs(list) do if his == nil and d ~= m.add then his = d end end end
                menu.close()
                if his == nil then return end
                pads.take(his, m.add)
                pads.button(1, true)
            end or nil }
    end
    for p = 1, two and 2 or 0 do
        local at = m.pick[p]
        if at == nil then at = now[p] end
        local n = 0
        for i, d in ipairs(list) do if d == at then n = i end end
        rows[#rows + 1] = { HL_TR("Player " .. p .. " controller"), names[at] or HL_TR("None"), new = at ~= now[p],
            turn = function(d) m.pick[p] = list[(math.max(n, d < 0 and 1 or 0) + d - 1) % #list + 1] end,
            go = function() if at ~= nil and at ~= now[p] then menu.close() menu.give(p, at) end end }
    end
    if two then
        if gear.on then
            local F, n = gear.FACES, 0
            for i, f in ipairs(F) do if f == gear.face then n = i end end
            local at = m.pick.face or n
            rows[#rows + 1] = { HL_TR(who == 1 and "Player 2 plays as" or "Play as"), gear.name(F[at]), new = at ~= n,
                turn = function(d) m.pick.face = (at + d) % (#F + 1) end,
                go = function() if at ~= n then menu.close() gear.be(F[at]) end end }
        end
        rows[#rows + 1] = { HL_TR(who == 1 and "Player 2's name" or "Name"), gear.name2(), go = function() menu.write(who) end }
        rows[#rows + 1] = { HL_TR(who == 1 and "Player 2's character creator" or "Character creator"), go = function() if hostInControl() then menu.close() gear.acOpen() end end }
    end
    if who == 1 then
        rows[#rows + 1] = { HL_TR("Damage to enemies"), menu.hits == 100 and HL_TR("Full") or HL_TR("%d%% each"):format(menu.hits), turn = function(d)
            local i = 1
            for k, h in ipairs(menu.HITS) do if h == menu.hits then i = k end end
            menu.hits = menu.HITS[(i + d - 1) % #menu.HITS + 1]
            menu.save()
        end }
        rows[#rows + 1] = { HL_TR("Enemies"), HL_TR(menu.turns and "Take turns" or "Relentless"), turn = function() menu.turns = not menu.turns menu.save() end }
        rows[#rows + 1] = { HL_TR("Safe graphics"), HL_TR(pc.safe and "On" or "Off"), turn = function()      -- v111: no ray tracing, no frame generation while both play
            pc.safe = not pc.safe
            menu.save()
            if session.joined then pc.apply() end
            log("menu: safe graphics " .. (pc.safe and "on" or "off"))
        end }
    end
    if two then rows[#rows + 1] = { HL_TR(who == 1 and "Bring player 2 here" or "Go to player 1"), go = function() menu.close() keep.asked = os.clock() end } end
    if two then rows[#rows + 1] = { HL_TR(who == 1 and "Remove player 2" or "Leave"), go = function() menu.close() requestLeave() end } end
    return rows
end
function menu.font(name)
    menu.fonts = menu.fonts or {}
    if not valid(menu.fonts[name]) then for _, f in ipairs(all("Font")) do if f:GetFName():ToString() == name then menu.fonts[name] = f end end end
    return menu.fonts[name]
end
function menu.colour(c) return { SpecifiedColor = { R = c[1], G = c[2], B = c[3], b = c[3], A = 1 }, ColorUseRule = 0 } end
menu.GOLD, menu.WHITE, menu.GREY = { 0.83, 0.62, 0.26 }, { 0.87, 0.85, 0.78 }, { 0.42, 0.41, 0.38 }
function menu.frame(who, name)      -- the window with its title, and what makes things for it
    local pc = who == 1 and hostController() or created
    local w = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary"):Create(pc, StaticFindObject("/Script/UMG.UserWidget"), pc)
    local tree = valid(w) and w.WidgetTree or nil
    assert(valid(tree), "no window")
    local function new(class) local o = StaticConstructObject(StaticFindObject("/Script/UMG." .. class), tree) assert(valid(o), class) return o end
    local function text(font, face, size, c)
        local t = new("TextBlock")
        local f = t.Font
        if menu.font(font) then f.FontObject, f.TypefaceFontName = menu.font(font), FName(face) end
        f.Size = size
        t:SetFont(f)
        t:SetColorAndOpacity(menu.colour(c))
        return t
    end
    local back, box, canvas = new("Border"), new("VerticalBox"), new("CanvasPanel")
    back:SetBrushColor({ R = 0.004, G = 0.005, B = 0.012, b = 0.012, A = 0.93 })
    back:SetPadding({ Left = 34, Top = 18, Right = 34, Bottom = 16 })
    back:SetContent(box)
    tree.RootWidget = canvas
    local slot = canvas:AddChildToCanvas(back)
    slot:SetAutoSize(true)
    slot:SetAnchors({ Minimum = { X = 0.5, Y = 0.5 }, Maximum = { X = 0.5, Y = 0.5 } })
    slot:SetAlignment({ X = 0.5, Y = 0.5 })
    slot:SetPosition({ X = 0, Y = 0 })
    local title = text("UI_FNT_Header", "font", 24, menu.GOLD)
    title:SetText(FText(HL_TR(name)))
    box:AddChildToVerticalBox(title):SetPadding({ Left = 0, Top = 0, Right = 0, Bottom = 8 })
    return w, box, new, text
end
function menu.make(who, n)      -- the menu: n rows of two columns, a line that tells the buttons
    local w, box, new, text = menu.frame(who, "Split screen")
    local grid = new("GridPanel")
    box:AddChildToVerticalBox(grid)
    local rows, left = {}, HL_TEXTS.now == "arAE" and 1 or 0      -- Arabic is read from the right: what a row is about stands there
    for i = 1, n do
        rows[i] = { text("UI_FNT_Body", "Body", 19, menu.WHITE), text("UI_FNT_Body", "Body", 19, menu.WHITE) }
        grid:AddChildToGrid(rows[i][1], i - 1, left):SetPadding({ Left = 40 * left, Top = 4, Right = 40 * (1 - left), Bottom = 4 })
        grid:AddChildToGrid(rows[i][2], i - 1, 1 - left):SetPadding({ Left = 0, Top = 4, Right = 0, Bottom = 4 })
    end
    local hint = text("UI_FNT_Body", "Body", 14, menu.GREY)
    box:AddChildToVerticalBox(hint):SetPadding({ Left = 0, Top = 10, Right = 0, Bottom = 0 })
    assert(w:AddToPlayerScreen(10000), "not shown")
    return w, rows, hint, HL_TEXTS.now
end
-- v101: a page to write player 2's name on. With a controller the letters are picked from a table; whoever has the keyboard writes
-- in a text field of the game's own kind.
function HL_CHARS(s)
    local t = {}
    for c in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do t[#t + 1] = c end
    return t
end
function menu.pages()       -- { rows of letters, mark: what its button says, low/up: the page of the other case }
    local P, now = {}, HL_TEXTS.now
    local function page(s, mark)
        local r, c = {}, HL_CHARS(s)
        for i = 1, #c, 13 do r[#r + 1] = { table.unpack(c, i, math.min(i + 12, #c)) } end
        if #r[#r] > 11 then r[#r + 1] = {} end
        for _, x in ipairs({ "'", "-" }) do table.insert(r[#r], x) end      -- the two signs a name can have
        P[#P + 1] = { rows = r, mark = mark }
        return #P
    end
    local function pair(a, b) P[a].low, P[b].up = b, a end
    local own, marks = HL_TEXTS.alphabets and HL_TEXTS.alphabets[now], HL_TEXTS.marks and HL_TEXTS.marks[now] or { "", "" }
    for _, s in ipairs(own or {}) do page(s, table.concat(HL_CHARS(s), "", 1, 3)) end
    if own and own.cases then pair(1, 2) end
    pair(page("ABCDEFGHIJKLMNOPQRSTUVWXYZ" .. marks[1], "ABC"), page("abcdefghijklmnopqrstuvwxyz" .. marks[2], "abc"))
    return P
end
function menu.nameNew(keys, name, f, done)      -- f: the field to begin with, 1 the first name, 2 the last; done(first, last)
    local a, b = (name or "\t"):match("^(.-)\t(.*)$")
    local e = { t = { HL_CHARS(a), HL_CHARS(b) }, P = menu.pages(), page = 1, r = 1, c = 1, keys = keys, done = done }
    menu.nameTo(e, f)
    return e
end
function menu.nameTo(e, f)       -- goes to the other field
    e.f = f
    local P = e.P[e.page]
    e.page = #e.t[f] > 0 and P.low or #e.t[f] == 0 and P.up or e.page
    if e.keys and e.field then after(60, function() if e.f == f and valid(e.field[f]) then e.field[f]:SetKeyboardFocus() end end) end      -- (Enter takes the focus away)
end
function menu.write(who)    -- opens the page
    local m = menu.on[who]
    local keys = pads.keys == (who == 1 and "host" or "guest")
    if m.from ~= nil then keys = m.from == "keys" end
    m.name = menu.nameNew(keys, gear.called, 1, function(a, b)
        gear.call(a, b)
        gear.keep()
        if session.joined then hud.voices() end
        log("menu: player 2 is called " .. (gear.called and "by a name of their own" or "player 2"))
    end)
end
-- v102: a field of the game's character creator, chosen with a controller: the same page over it, on the whole window
function gear.acLetters(f, a, b)
    if menu.on[2] then return end
    local m = { at = 1, pick = {}, rows = {}, whole = true }
    m.name = menu.nameNew(false, a .. "\t" .. b, f, function(x, y)
        local ac = gear.ac
        if ac and valid(ac.last) then for i, s in ipairs({ x, y }) do gear.acField(ac.last, i):SetText(FText(s)) end end
    end)
    menu.on[2] = m
    local ok, e = pcall(menu.draw, 2)
    if not ok then log("menu: ERROR " .. tostring(e)) menu.close(2) return end
    menu.tell()
    menu.run()
end
function menu.wrote(who, a, b)      -- closes the page; without a name nothing is changed
    local m = menu.on[who]
    local e = m.name
    m.name = nil
    if m.w and valid(m.w) then m.w:RemoveFromParent() end
    m.w = nil
    if a then e.done(a, b) end      -- (first: a field of the game keeps what it holds when the focus leaves it)
    pcall(function() StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary"):SetFocusToGameViewport() end)
    if m.whole then menu.close(who) end
end
function menu.nameDone(who)
    local m = menu.on[who]
    local e = m.name
    local a, b = gear.clean(table.concat(e.t[1])), gear.clean(table.concat(e.t[2]))
    local err, f = nil, nil
    if not m.whole then err, f = gear.wrong(a, b) end      -- (the creator looks itself)
    if not err then menu.wrote(who, a, b) return end
    e.err, e.r, e.c = err, 1, 1
    menu.nameTo(e, f)
end
function menu.nameWatch(who)        -- what the keyboard writes, by the same rules
    local e = menu.on[who].name
    if not e or not e.keys or not e.field then return end
    for i, f in ipairs(e.field) do
        if not valid(f) then return end
        local s = f:GetText():ToString()
        local c = gear.clean(s, true)
        if c ~= s then f:SetText(FText(c)) end
        if table.concat(e.t[i]) ~= c then
            e.t[i] = HL_CHARS(c)
            if e.err then e.err = nil menu.nameDraw(who) end
        end
        if f:HasKeyboardFocus() then e.f = i end
    end
end
function menu.nameEvent(who, what)      -- 1 up, 2 down, 3 left, 4 right, 5 yes, 6 no
    local m = menu.on[who]
    local e = m.name
    e.err = nil
    if e.keys then
        menu.nameWatch(who)
        if what == 6 then menu.wrote(who)
        elseif what <= 2 then menu.nameTo(e, what)
        elseif what == 5 then if e.f == 1 then menu.nameTo(e, 2) else menu.nameDone(who) end end
        return
    end
    local rows, t, B = e.P[e.page].rows, e.t[e.f], 5
    local last = #rows + 1      -- the row of the buttons: other letters, space, delete, the other field, done
    local function wide(r) return r == last and B or #rows[r] end
    local function delete()
        table.remove(t)
        if #t == 0 then e.page = e.P[e.page].up or e.page end
    end
    if what <= 2 then
        local r = (e.r + (what == 1 and -2 or 0)) % last + 1
        if r == last then e.c = math.ceil(e.c * B / 13) elseif e.r == last then e.c = math.floor(e.c * 13 / B) end
        e.r, e.c = r, math.min(e.c, wide(r))
    elseif what <= 4 then e.c = (e.c + (what == 3 and -2 or 0)) % wide(e.r) + 1
    elseif what == 6 then if #t > 0 then delete() elseif e.f == 2 then menu.nameTo(e, 1) else menu.wrote(who) end
    elseif e.r < last then
        if #t < gear.LETTERS then t[#t + 1] = rows[e.r][e.c] end
        e.page = e.P[e.page].low or e.page      -- after a large letter the small ones
        e.r = math.min(e.r, #e.P[e.page].rows)
        e.c = math.min(e.c, #e.P[e.page].rows[e.r])
    elseif e.c == 1 then
        e.page = e.page % #e.P + 1
        e.r = #e.P[e.page].rows + 1
    elseif e.c == 2 then if #t > 0 and #t < gear.LETTERS and t[#t] ~= " " then t[#t + 1] = " " e.page = e.P[e.page].up or e.page end
    elseif e.c == 3 then delete()
    elseif e.c == 4 then menu.nameTo(e, 3 - e.f) e.r, e.c = 1, 1
    else menu.nameDone(who) end
end
function menu.nameOf(f) return f == 1 and gear.said("Menu_FirstName", "First name") or gear.said("Menu_LastName", "Last name") end
function menu.nameMake(who)
    local m = menu.on[who]
    local e = m.name
    local w, box, new, text = menu.frame(who, who == 1 and "Player 2's name" or "Name")
    m.w, m.lang, m.t, e.cells, e.size, e.line, e.field = w, HL_TEXTS.now, {}, {}, #e.P[e.page].rows, {}, nil
    local two, left, field = new("GridPanel"), HL_TEXTS.now == "arAE" and 1 or 0, {}
    for i = 1, 2 do
        local t = text("UI_FNT_Body", "Body", 19, menu.GREY)
        t:SetText(FText(menu.nameOf(i)))
        two:AddChildToGrid(t, i - 1, left):SetPadding({ Left = 24 * left, Top = 6, Right = 24 * (1 - left), Bottom = 4 })
        if e.keys then
            local wide, f = new("SizeBox"), new("EditableTextBox")
            wide:SetMinDesiredWidth(360)
            f:SetText(FText(table.concat(e.t[i])))
            pcall(function()      -- as large as the menu's own texts, and in a font that has the letters of the language
                local font = f.WidgetStyle.Font
                if menu.font("UI_FNT_Body") then font.FontObject, font.TypefaceFontName = menu.font("UI_FNT_Body"), FName("Body") end
                font.Size = 20
                f.SelectAllTextWhenFocused = true
            end)
            wide:SetContent(f)
            two:AddChildToGrid(wide, i - 1, 1 - left):SetPadding({ Left = 0, Top = 4, Right = 0, Bottom = 4 })
            field[i] = f
        else
            e.line[i] = text("UI_FNT_Body", "Body", 22, menu.WHITE)
            two:AddChildToGrid(e.line[i], i - 1, 1 - left)
        end
    end
    box:AddChildToVerticalBox(two):SetPadding({ Left = 0, Top = 0, Right = 0, Bottom = 8 })
    e.wrong = text("UI_FNT_Body", "Body", 16, { 0.8, 0.2, 0.1 })
    box:AddChildToVerticalBox(e.wrong):SetPadding({ Left = 0, Top = 0, Right = 0, Bottom = 4 })
    if e.keys then e.field = field else
        local function cell(grid, r, c, side)
            local b, t = new("Border"), text("UI_FNT_Body", "Body", 19, menu.WHITE)
            b:SetPadding({ Left = side, Top = 2, Right = side, Bottom = 2 })
            b:SetHorizontalAlignment(2)
            b:SetContent(t)
            grid:AddChildToGrid(b, r, c)
            return { b = b, t = t }
        end
        local grid, low = new("GridPanel"), new("GridPanel")
        for r = 1, e.size do e.cells[r] = {} for c = 1, 13 do e.cells[r][c] = cell(grid, r - 1, c - 1, 9) end end
        e.cells[e.size + 1] = {}
        for c = 1, 5 do e.cells[e.size + 1][c] = cell(low, 0, c - 1, 14) end
        box:AddChildToVerticalBox(grid)
        box:AddChildToVerticalBox(low):SetPadding({ Left = 0, Top = 6, Right = 0, Bottom = 0 })
    end
    m.hint = text("UI_FNT_Body", "Body", 14, menu.GREY)
    box:AddChildToVerticalBox(m.hint):SetPadding({ Left = 0, Top = 10, Right = 0, Bottom = 0 })
    if m.whole then w:AddToViewport(10000) w:SetAnchorsInViewport({ Minimum = { X = 0.5, Y = 0 }, Maximum = { X = 1, Y = 1 } }) else assert(w:AddToPlayerScreen(10000), "not shown") end
    if e.keys then e.field[e.f]:SetKeyboardFocus() end
end
function menu.nameDraw(who)
    local m = menu.on[who]
    local e = m.name
    if valid(m.w) and (not e.cells or m.lang ~= HL_TEXTS.now or not e.keys and e.size ~= #e.P[e.page].rows) then m.w:RemoveFromParent() m.w = nil end
    if not valid(m.w) then menu.nameMake(who) end
    local function say(key, what) return HL_TR(key) .. HL_TR(": ") .. HL_TR(what) end
    e.wrong:SetText(FText(e.err and gear.said(e.err, "This name cannot be used") or ""))
    e.wrong:SetVisibility(e.err and 0 or 1)
    if e.keys then
        m.hint:SetText(FText(say("Enter", "confirm") .. "    " .. say("Esc", "back")))
        return
    end
    local P = e.P[e.page]
    for i, l in ipairs(e.line) do
        l:SetText(FText(table.concat(e.t[i]) .. (i == e.f and "_" or "")))
        l:SetColorAndOpacity(menu.colour(i == e.f and menu.GOLD or menu.WHITE))
    end
    for r, row in ipairs(e.cells) do
        for c, x in ipairs(row) do
            local here = r == e.r and c == e.c
            local s = P.rows[r] and (P.rows[r][c] or "") or ({ e.P[e.page % #e.P + 1].mark, HL_TR("Space"), HL_TR("Delete"), menu.nameOf(3 - e.f), HL_TR("Done") })[c]
            x.t:SetText(FText(s))
            x.t:SetColorAndOpacity(menu.colour(here and { 0.004, 0.005, 0.012 } or menu.WHITE))
            x.b:SetBrushColor({ R = menu.GOLD[1], G = menu.GOLD[2], B = menu.GOLD[3], b = menu.GOLD[3], A = here and 1 or 0 })
        end
    end
    m.hint:SetText(FText(say("A / Cross", e.r <= #P.rows and "write" or "confirm") .. "    " .. say("B / Circle", (#e.t[e.f] > 0 or e.f == 2) and "delete" or "back")))
end
function menu.draw(who)
    local m = menu.on[who]
    if HL_LANG() then log("language: " .. HL_TEXTS.now) end      -- (it can be changed in play)
    if session.joined and hud.word ~= gear.word() then hud.voices() end
    if m.name then menu.nameDraw(who) return end
    local rows = menu.rows(who)
    if valid(m.w) and (#rows ~= #m.t or m.lang ~= HL_TEXTS.now) then m.w:RemoveFromParent() m.w = nil end
    if not valid(m.w) then m.w, m.t, m.hint, m.lang = menu.make(who, #rows) end
    m.rows, m.at = rows, math.min(m.at, #rows)
    for i, r in ipairs(rows) do
        local c = menu.colour(i == m.at and menu.GOLD or menu.WHITE)
        m.t[i][1]:SetText(FText(r[1]))
        m.t[i][1]:SetColorAndOpacity(c)
        m.t[i][2]:SetText(FText(not r[2] and "" or i == m.at and r.turn and "<  " .. r[2] .. "  >" or r[2]))
        m.t[i][2]:SetColorAndOpacity(c)
    end
    local keys = pads.keys == (who == 1 and "host" or "guest")
    if m.from ~= nil then keys = m.from == "keys" end
    local ok, no = keys and "Enter" or "A / Cross", keys and "Esc" or "B / Circle"
    local r = rows[m.at]
    local function say(key, what) return HL_TR(key) .. HL_TR(": ") .. HL_TR(what) end
    m.hint:SetText(FText(r.new and say(ok, "use this one") .. "    " .. say(no, "keep the old one")
        or say(keys and "Arrows" or "D-pad", r.turn and "choose and change" or "choose") .. (r.turn and not r.both and "" or "    " .. say(ok, "confirm")) .. "    " .. say(no, "close")))
end
function menu.tell()       -- the native side: whose buttons are the menu's now
    writeNativeIn(string.format("%d %d %d\n", menu.on[2] and 1 or 0, menu.on[1] and 1 or 0, menu.on[1] and not session.joined and 1 or 0))
    sessionNative("hl_menu_input")
end
function menu.close(who)
    local any, back = false, {}
    for p = 1, 2 do
        local m = menu.on[p]
        if m and (who == nil or who == p) then
            menu.on[p], any = nil, true
            pcall(function() if valid(m.w) then m.w:RemoveFromParent() end end)
            if m.broom then back[p] = m end
        end
    end
    if any then menu.tell() end
    for p, m in pairs(back) do
        if valid(m.broom) then
            pcall(function() m.broom:FinishSettingForceHoverValue(4, m.broom) end)
            if m.from ~= "keys" then writeNativeIn(p .. "\n") sessionNative("hl_menu_tap") end
        end
    end
end
-- v106: the menu opens in the air too (it is where "Bring player 2 here" is wanted). The broom waits where it is while the
-- menu is open. The left stick that is part of opening it switches a broom between hovering and flying on: pressed once more
-- for the game at the end (hl_menu_tap), it flies as before.
function menu.wait(who)
    local m, p = menu.on[who], who == 1 and hostPawnNow() or HL_HER()
    local b = m and valid(p) and p:GetAttachParentActor() or nil
    if not valid(b) or not b:IsA(StaticFindObject("/Script/Phoenix.FlyingBroom")) then return end
    b:StartSettingForceHoverValue(true, 4, b)      -- 4: PassiveCinematic, above what the game's own abilities ask for
    m.broom = b
end
function menu.open(who)
    if menu.on[who] or gear.ac or session.busy or hud.wasMenu or hud.sceneOf or hud.photoOn then return end
    if not hostInControl(true) or (who == 2 and not (session.joined and valid(created))) then return end
    menu.on[who] = { at = 1, pick = {}, from = select(3, pads.who()) }
    local ok, e = pcall(menu.draw, who)
    if not ok then log("menu: ERROR " .. tostring(e)) menu.close(who) return end
    menu.tell()
    log("menu: open for player " .. who)
    ok, e = pcall(menu.wait, who)
    if not ok then log("menu: the broom does not wait: " .. tostring(e)) end
    menu.run()
end
function menu.event(e)
    local who, what = (e - 1) // 8 == 1 and 1 or 2, (e - 1) % 8      -- 0 open, 1 up, 2 down, 3 left, 4 right, 5 yes, 6 no
    local m = menu.on[who]
    if what == 0 then if m then menu.close(who) else menu.open(who) end return end
    if not m or not m.rows then return end
    if m.name then
        menu.nameEvent(who, what)
        for p = 1, 2 do if menu.on[p] then menu.draw(p) end end
        return
    end
    local r = m.rows[m.at]
    if what == 1 or what == 2 then m.at, m.pick = (m.at + (what == 1 and -2 or 0)) % #m.rows + 1, {}
    elseif what == 3 or what == 4 then if r.turn then r.turn(what == 3 and -1 or 1) end
    elseif what == 5 then if r.go then r.go() elseif r.turn then r.turn(1) end
    elseif r.new then m.pick = {}
    else menu.close(who) end
    for p = 1, 2 do if menu.on[p] then menu.draw(p) end end
end
function menu.poll()       -- the number of values is the event, see hl_menu_poll
    if menu.ask == nil then menu.ask = package.loadlib(SESSION_NATIVE, "hl_menu_poll") or false end
    for _ = 1, 16 do
        local e = menu.ask and select("#", menu.ask(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16)) or 0
        if e == 0 then return end
        local ok, why = pcall(menu.event, e)
        if not ok then log("menu: ERROR " .. tostring(why)) menu.close() return end
    end
end
function menu.run()        -- a quicker look at the buttons while one is open
    if menu.running then return end
    menu.running = true
    local function step()
        if not (menu.on[1] or menu.on[2]) then menu.running = false return end
        menu.poll()
        for p = 1, 2 do
            local m = menu.on[p]
            if m and (not valid(m.w) or session.busy or (p == 2 and not session.joined) or (m.whole and not gear.ac or not m.whole and (hud.wasMenu or hud.sceneOf))) then menu.close(p)
            elseif m and m.name then
                local ok, e = pcall(menu.nameWatch, p)
                if not ok then log("menu: ERROR " .. tostring(e)) menu.close(p) end
            end
        end
        after(33, step)
    end
    after(33, step)
end
function menu.health(o)
    local i = nil
    if valid(o) then pcall(function() i = o:GetObjectStateInfo() end) end      -- with the map open he drives something without health
    return valid(i) and i:GetHealth() or 0
end
-- Two against the enemies: what a wizard does to them is shared, and the nearest ones, up to two for each player, do not wait
-- for their turn. Both only while two play, on top of the game's own difficulty.
function menu.foes(over)
    local two = session.joined and not session.busy and hud.on and valid(created) and not over
    local up = {}
    if two then
        for _, p in ipairs({ hostPawnNow(), HL_HER() }) do
            if menu.health(p) > 0 then up[#up + 1] = p:K2_GetActorLocation() end
        end
    end
    local share = #up == 2 and menu.hits or 100
    if (two or menu.harm) and share ~= menu.harm then
        menu.harm = share
        writeNativeIn(share .. "\n")
        sessionNative("hl_harm_on")
    end
    if not two then menu.harm = nil end
    local want = {}
    if #up > 0 and two and not menu.turns then
        local out, near = {}, {}
        UEHelpers.GetGameplayStatics():GetAllActorsOfClass(UEHelpers.GetWorld(), StaticFindObject("/Script/Phoenix.Enemy_Character"), out)
        for _, a in ipairs(out) do
            local e = a.get and a:get() or a
            local c = get(e, "EnemyAIComponent")
            local info = valid(c) and menu.health(e) > 0 and e:GetObjectStateInfo() or nil
            if valid(info) and not info:IsABossCharacter() then
                local l = e:K2_GetActorLocation()
                for i, p in ipairs(up) do
                    local d = (l.X - p.X) ^ 2 + (l.Y - p.Y) ^ 2 + (l.Z - p.Z) ^ 2
                    if d < 3000 ^ 2 then near[i] = near[i] or {} table.insert(near[i], { d = d, c = c }) end
                end
            end
        end
        for _, n in pairs(near) do
            table.sort(n, function(a, b) return a.d < b.d end)
            for k = 1, math.min(2, #n) do want[addrOf(n[k].c)] = n[k].c end
        end
    end
    for k, o in pairs(menu.mine) do
        if not want[k] then
            if valid(o.c) then pcall(function() o.c:SetAlwaysMyTurn(o.was) end) end
            menu.mine[k] = nil
        end
    end
    for k, c in pairs(want) do
        if not menu.mine[k] then
            menu.mine[k] = { c = c, was = c.bAlwaysMyTurn == true }
            c:SetAlwaysMyTurn(true)
            log("enemies: " .. c:GetOuter():GetClass():GetFName():ToString() .. " does not wait for its turn")
        end
    end
end
menu.load()
hud.keysHers = pads.keys == "guest"
-- v112: is a game loaded? The title screen has a wizard too, at 0, 0. It was taken for a game: the clicks in the first menus
-- counted as playing with the keyboard, and Start pressed there brought in player 2 as soon as the save was loaded.
function pads.world()
    local p = hostPawnNow()
    if not valid(p) then return false end
    local l = p:K2_GetActorLocation()
    return math.abs(l.X) > 2 or math.abs(l.Y) > 2
end
function pads.button(code, chosen)
    if code == 1 then
        if session.joined or session.busy then return end
        if session.want then log("pads: Start on the guest's pad: she is already on her way") return end
        if not pads.world() then log("pads: Start on the guest's pad: no game loaded; ignored") return end
        if not chosen then      -- v77: whoever plays is player 1, and the controller whose Start was pressed is player 2's
            local plays, asks = pads.who()
            local seen = nativeLast()
            if asks == nil or plays == asks then log("pads: Start on the player's own controller; nothing to do") return end
            if plays == nil then      -- nothing was used yet
                local list, _, now = menu.devices()
                plays = now[1] ~= asks and now[1] or nil
                for _, d in ipairs(list) do if plays == nil and d ~= asks then plays = d end end
            end
            log("pads: " .. tostring(seen))
            pads.take(plays, asks)
        end
        if hostInControl() then
            log("pads: Start on the guest's pad: join")
            requestJoin()
        else
            log("pads: Start on the guest's pad: the host is busy; she joins when he is back in control")
            session.joinFull = true
            keeperStart()
        end
    elseif code == 2 then
        log("pads: Start held on the guest's pad: leave")
        requestLeave()
    elseif code == 3 then
        after(1000, function() padRoles(session.joined) end)
        after(4000, function() padRoles(session.joined) end)      -- Steam lists a new pad late
    elseif code == 4 then
        -- her short Start press went on to the game, or (v55) she pressed her map button: the menu that opens now is hers.
        -- Not while one is open already, or her press would take over his.
        if not hud.wasMenu then hud.tapped = os.clock() end
    elseif code == 5 then      -- v88: he has the keyboard alone and has picked up a controller nobody had: it is his, the keyboard stays his
        local slot = tonumber((nativeQuiet("hl_pads_free") and nativeLast() or ""):match("pads free: (%-?%d+)"))
        if not slot or slot < 0 or not session.joined or pads.keys ~= "host" then return end
        local names, now = select(2, menu.devices())
        if not names[slot] or not now[2] or now[2] == slot then return end
        pads.take(slot, now[2])
        padRoles(true)
    end
end
-- v88: which handlers of the missions now loaded are for walking in or out of a place, and which things are there to be
-- looked at. The module leaves them out for her. A look at all loaded levels takes about 1 ms; it is told only when it changed.
hud.story = { seen = {}, told = "" }
hud.story.THINGS = { "/Game/Environment/Intro/Blueprints/BP_INT_Interact.BP_INT_Interact_C", "InteractionInitiated",
    "/Game/Gameplay/Blueprints/Utilities/BP_Interact_SetStat.BP_Interact_SetStat_C", "Interact" }
function hud.storyWatch()
    local q, here, list = hud.story, {}, {}
    local levels = UEHelpers.GetWorld().Levels
    for i = 1, #levels do
        local s = get(levels[i], "LevelScriptActor")
        local c = valid(s) and s:GetClass() or nil
        if valid(c) then
            local a, n = addrOf(c), nil
            local e = q.seen[a]
            if e then n = c:GetFName():ToString() if n ~= e.name then e = nil end end      -- another one in its place
            if not e then
                n = n or c:GetFName():ToString()
                e = { name = n }
                if n:find("^M_") then
                    c:ForEachFunction(function(f)
                        if f:GetFName():ToString():find("Overlap%w*__DelegateSignature$") then e[#e + 1] = string.format("%.0f 1", addrOf(f)) end
                    end)
                end
            end
            here[a] = e
            for _, l in ipairs(e) do list[#list + 1] = l end
        end
    end
    q.seen = here
    for i = 1, #q.THINGS, 2 do
        local c = HL_LOADED(q.THINGS[i])
        local f = valid(c) and StaticFindObject(q.THINGS[i] .. ":" .. q.THINGS[i + 1]) or nil
        if valid(f) then list[#list + 1] = string.format("%.0f 3", addrOf(c)) list[#list + 1] = string.format("%.0f 2", addrOf(f)) end
    end
    table.sort(list)
    local text = #list .. "\n" .. table.concat(list, "\n") .. "\n"
    if text == q.told then return end
    q.told = text
    writeNativeIn(text)
    sessionNative("hl_story_on")
end
-- v114: the host stands still and only the mouse answers (the user, January 1, after player 2 had left). Two things the game
-- keeps on a wizard do that, both tried by hand. It sets them on "the player" when something begins and takes them back from
-- "the player" when it ends; with two wizards that can be one each. Which scene did it for the user is not known: it did not
-- come back in the tests.
--   counters: a scene that takes the controls away (USceneAction_GameOptions) adds 1 to the ten in SCENE and takes 1 off at its
--             end. Above 0 MovingDisabledStack stops walking; Esc and the mouse go on, no rule shows it. DisableAllStack too
--   InUI:     "in a menu", on without a window: no key, no stick, no Esc; the mouse goes on. Hers is cleared by the keeper
-- InUI goes after 2.5 s in which the game itself says that no window is open. The counters are raised by real scenes too, so
-- they go only after 8 s in which he stands in his ordinary way, with nothing open, no scene, and a walking key or stick held.
-- From the first join on, also alone. Standing with the key held for another reason is told in the log, three times at most.
hud.free = { stuck = 0, still = 0, told = 0, block = 0,
    RULES = { "InUI", "noMoving", "noNavigation", "InStation", "InFastTravel", "IsCurtainDown", "isTalking", "IsReacting", "PartialBodyBusy", "UsingKeyboardInput" },
    SCENE = { "MovingDisabledStack", "CasualModeStack", "DodgingDisabledStack", "JumpingDisabledStack", "SpellsDisabledStack", "IdlingDisabledStack", "AimModeStack",
        "UIMenusDisabledStack", "ContextualInputDisabledStack", "PhotoModeDisabledStack", "RevelioDisabledStack" } }
function hud.freeHost()
    local f = hud.free
    if session.joined then f.ever = true end
    if not f.ever then return end
    local pc = not session.busy and hostController()
    local hp = pc and valid(pc) and get(pc, "Pawn")
    if not valid(f.ui) then f.ui = all("UIManager")[1] end
    if not hp or not valid(hp) or not valid(f.ui) or next(menu.on) or gear.ac or UEHelpers.GetGameplayStatics():IsGamePaused(UEHelpers.GetWorld())
        or f.ui:GetIsUIShown() or f.ui:IsAsyncScreenLoadInProgress() or hud.scene(pc) then
        f.stuck, f.still, f.block, f.at = 0, 0, 0, nil
        return
    end
    local g = flagsOf(hp)
    local function rule(n) return g:GetBoolVariable({ ElementName = FName(n) }) == true end
    local function count(n) return g:GetInt32Variable({ ElementName = FName(n) }) end
    f.stuck = rule("InUI") and f.stuck + 1 or 0
    if f.stuck >= 5 then
        f.stuck = 0
        g:SetBoolVariable(IN_UI, false)
        log("keys: the host's menu rule was left on with no window open; cleared, now " .. tostring(rule("InUI")))
    end
    local held = false
    for _, k in ipairs({ "W", "A", "S", "D" }) do held = held or pc:IsInputKeyDown({ KeyName = FName(k) }) end
    for _, k in ipairs({ "Gamepad_LeftX", "Gamepad_LeftY" }) do held = held or math.abs(pc:GetInputAnalogKeyState({ KeyName = FName(k) })) > 0.5 end
    local l = hp:K2_GetActorLocation()
    local x, y = l.X, l.Y
    f.still = held and f.at and (x - f.at[1]) ^ 2 + (y - f.at[2]) ^ 2 < 25 and f.still + 1 or 0
    f.at = held and { x, y } or nil
    local moving, every = count("MovingDisabledStack"), count("DisableAllStack")
    f.block = (moving > 0 or every > 0) and rule("IsIdling") and rule("InMoveAndIdle") and not rule("InStation") and not rule("isTalking") and f.block + 1 or 0
    if f.still == 4 and f.told < 3 then
        f.told = f.told + 1
        local o = {}
        for _, n in ipairs(f.RULES) do if rule(n) then o[#o + 1] = n end end
        for _, n in ipairs(f.SCENE) do if count(n) ~= 0 then o[#o + 1] = n .. "=" .. tostring(count(n)) end end
        log("keys: a walking key is held and the host stands (a wall, or a fault): " .. table.concat(o, " ") .. " DisableAllStack=" .. tostring(every) .. ", ignored " .. tostring(pc:IsMoveInputIgnored()))
    end
    if f.block >= 16 and f.still >= 2 then
        f.block, f.still = 0, 0
        local o = {}
        for _, n in ipairs(f.SCENE) do      -- the share of the scene only: a calm place has its own 1 on jumping
            local c = count(n)
            if moving > 0 and c > 0 then g:SetInt32Variable({ ElementName = FName(n) }, math.max(0, c - moving)) o[#o + 1] = n .. " " .. c .. ">" .. tostring(count(n)) end
        end
        if every > 0 then g:SetInt32Variable({ ElementName = FName("DisableAllStack") }, 0) o[#o + 1] = "DisableAllStack " .. every .. ">" .. tostring(count("DisableAllStack")) end
        log("keys: the host was held by a scene that is over; let go: " .. table.concat(o, ", "))
    end
end
-- v46: a menu that pauses the game is one for both: it gets the whole screen
function hud.menu()
    local menu = false
    if session.joined and not session.busy and valid(created) then
        pcall(function()
            if UEHelpers.GetGameplayStatics():IsGamePaused(UEHelpers.GetWorld()) then
                menu = flagsOf(hostPawnNow()):GetBoolVariable(IN_UI) == true or flagsOf(HL_HER()):GetBoolVariable(IN_UI) == true
            end
        end)
        menu = menu or gear.ac ~= nil
    end
    local scene = nil
    if session.joined and not session.busy and hud.on and not menu then
        pcall(function() scene = hud.scene(hostController()) and 2 or hud.scene(created) and 1 or nil end)
        if hud.sceneOf and scene and hud.scene(hud.sceneOf == 1 and created or hostController()) then scene = hud.sceneOf end      -- the first one goes first
    end
    if session.joined and not session.busy and hud.on then
        local pok, open = pcall(hud.photo)
        if not pok then log("photo mode: ERROR " .. tostring(open))
        elseif open then menu, scene = true, nil end          -- one window until it is over
    end
    hud.sceneN = scene ~= hud.sceneOf and (hud.sceneN or 0) + 1 or 0
    if hud.sceneN >= 2 or (menu and hud.sceneOf) then hud.sceneN = 0 hud.whole(scene) end
    local ok, half = pcall(hud.spellHalf)
    if not ok then hud.spell, half = nil, false end
    if menu and not half then
        ok, half = pcall(hud.lessonHalf)
        half = ok and half
    elseif hud.lesson and not menu then hud.lesson = nil end
    if not hud.sceneOf then hud.single(menu and not half) end
    if hud.wasMenu and not menu then
        spells.keep() gear.closed()
        local run = gear.run      -- a talent may have been bought; not over another save on the way to the main menu
        after(1500, function() if session.joined and hud.on and run == gear.run and gear.save() == gear.whose then gear.talents("a menu closed") end end)
    end
    if menu and not hud.wasMenu then gear.opened() end
    hud.wasMenu = menu
    -- a menu she opened with her Start button is driven by her pad (his B still goes back)
    local hers = menu and (hud.padsHers or (hud.tapped and os.clock() - hud.tapped < 2)) or false
    if hers ~= (hud.padsHers or false) then
        hud.padsHers = hers
        writeNativeIn(hers and "1\n" or "0\n")
        sessionNative("hl_menu_pads")
    end
    local s = hud.spell      -- v92: when she has the keyboard, only a window that is surely his keeps it out
    local his = s ~= nil and s.who == 2 and s.w ~= nil and not s.gone and hud.keysHers == true
    if his ~= (hud.hisTold or false) then
        hud.hisTold = his
        writeNativeIn(his and "1\n" or "0\n")
        sessionNative("hl_mouse_his")
    end
    -- v93: the ring of the menu cursor. The engine asks the first controller only whether to draw it, and the game switches
    -- it on at the controller whose menu it is: in hers the ring was missing. While hers is on, it is on at his too.
    local h = hostController()
    if valid(h) then
        if session.joined and valid(created) and created.bShowMouseCursor == true then
            if h.bShowMouseCursor == false then h.bShowMouseCursor, hud.ringLent = true, true end
        elseif hud.ringLent then
            hud.ringLent = nil
            local own = false
            pcall(function() own = flagsOf(hostPawnNow()):GetBoolVariable(IN_UI) == true end)
            if not own then h.bShowMouseCursor = false end      -- his own menu switches it off itself
        end
    end
    if not menu and hud.padsHers == false and hud.tapped and os.clock() - hud.tapped > 2 then hud.tapped = nil end
    spells.flag(menu)
end
function pads.start()
    if pads.on then return end
    local poll = package.loadlib(SESSION_NATIVE, "hl_btn_poll")
    if not poll then log("pads: this module has no hl_btn_poll; join with Ctrl+Alt+G") return end
    pads.on = true
    sessionNative("hl_padlog_start")
    after(500, function() padRoles(session.joined) end)
    local function loop()
        if pads.stop then pads.on = false log("pads: button loop stopped") return end
        local ok, e = pcall(function() pads.button(select("#", poll(1, 2, 3, 4, 5))) end)
        if not ok and pads.err ~= tostring(e) then pads.err = tostring(e) log("pads: ERROR " .. pads.err) end
        if not menu.running then menu.poll() end
        menu.beat = (menu.beat or 0) + 1
        if menu.beat % 5 == 0 then
            local wok, g = pcall(pads.world)
            g = wok and g
            if g ~= pads.inGame then pads.inGame = g nativeQuiet(g and "hl_pads_in_game" or "hl_pads_in_menu") end
        end
        if menu.beat % 10 == 0 then
            local fok, fe = pcall(menu.foes)
            if not fok and menu.err ~= tostring(fe) then menu.err = tostring(fe) log("enemies: ERROR " .. menu.err) end
        end
        if menu.beat % 10 == 4 and not rooms.walls.done and rooms.walls.tries < rooms.walls.MOST then       -- at the title screen, once
            local sok, se = pcall(rooms.wallFix)
            if not sok then rooms.walls.tries = rooms.walls.MOST log("walls: left as they are, " .. tostring(se)) end
        end
        if menu.beat % 5 == 2 and not hud.free.off then
            local fok, fe = pcall(hud.freeHost)
            if not fok then
                hud.free.bad = (hud.free.bad or 0) + 1
                if hud.free.bad >= 20 then hud.free.off = true log("keys: ERROR " .. tostring(fe)) end
            else hud.free.bad = 0 end
        end
        if gear.ac then
            local aok, ae = pcall(gear.acTick)
            if not aok then log("creator: ERROR " .. tostring(ae)) gear.acClose("an error") end
        end
        if session.joined then
            hud.menu()
            if not session.busy and hud.on and valid(created) and valid(hostController()) then
                local cok, ce = pcall(hud.cutscene)
                if not cok then hud.cut.off = true log("cutscene: ERROR " .. tostring(ce)) pcall(hud.cutShow, "an error") end
            end
            if not session.busy and valid(created) and valid(hostController()) then
                local eok, ee = pcall(hud.eye)
                if not eok and hud.eyeErr ~= tostring(ee) then hud.eyeErr = tostring(ee) log("camera: ERROR " .. hud.eyeErr) end
            end
        end
        if session.joined and hud.on and not session.busy and valid(created) then
            local aok, ae = pcall(hud.aim)
            if not aok and hud.aimErr ~= tostring(ae) then hud.aimErr = tostring(ae) log("hud: her target: ERROR " .. hud.aimErr) end
            hud.beat = (hud.beat or 0) + 1
            local hok, he = pcall(hud.hint)
            if hok then hok, he = pcall(hud.fade) end
            if hok and hud.beat % 10 == 0 and not hud.sceneOf and not hud.one then hok, he = pcall(hud.map) end
            if hok and hud.beat % 5 == 0 then hok, he = pcall(hud.aimLesson) end
            if hok and hud.beat % 20 == 7 then hok, he = pcall(spells.story) end
            if hud.beat % 5 == 1 then for _, t in pairs(hud.twins) do pcall(hud.tableShow, t) end end
            if hud.beat % 30 == 3 and not hud.tablesBad then
                local tok, te = pcall(hud.tables)
                if not tok then hud.tablesBad = true log("tables: ERROR " .. tostring(te)) end
            end
            if hok and hud.beat % 20 == 13 then hok, he = pcall(hud.storyWatch) end
            if hud.beat % 20 == 17 then gear.sing() end
            if hok and hud.again and hud.beat % 4 == 1 then hok, he = pcall(hud.taskAgain) end
            if hok and hud.beat % 10 == 0 and not hud.sign.on then hok, he = pcall(hud.signs) end
            if not hud.xps.off then
                local xok, xe = pcall(hud.xp)
                if not xok then hud.xps.off = true pcall(hud.xpOff) log("xp: ERROR " .. tostring(xe)) end
            end
            if not hud.blipBad then      -- after an error: not again until the mod is loaded anew
                local bok, be = pcall(hud.blips)
                if not bok then hud.blipBad = true log("map: the other player's arrow: ERROR " .. tostring(be)) end
            end
            if not hok and hud.hintErr ~= tostring(he) then hud.hintErr = tostring(he) log("hud: hint, map or fade: ERROR " .. hud.hintErr) end
        end
        after(100, loop)
    end
    after(1000, loop)
end

-- v31: focus experiment. Which focus step lets player 2's pad reach the guest, which one breaks
-- the host's pause / jump / dodge, and can the UI focus be given back?
--   Ctrl+F5  focus A: WidgetBlueprintLibrary:SetInputMode_GameOnly(guest controller)
--   Ctrl+F6  focus B: WidgetBlueprintLibrary:SetFocusToGameViewport()   (all Slate users)
--   Ctrl+F7  give UI focus back: UMGFocusWidget:AcquireFocus() on every widget that had focus
--            at the last Ctrl+F8 mark or join
--   Ctrl+F8  mark: log the state now and record the focused UI widgets
-- A monitor logs, once per second while joined (and 20 s after a mark or leave), when anything
-- changes: each wizard's GameLogic input flags and the UI widgets that hold focus.
local FLAGS = { "UsingKeyboardInput", "SpellModifierButton", "SpellModifier", "FaceButtonModifier", "InUI" }
local glShape = nil          -- the argument shape that works for GetGameLogicBoolVariable
local glDiscovered = false
local function discoverGameLogic()
    if glDiscovered then return end
    glDiscovered = true
    pcall(function()
        local fn = StaticFindObject("/Script/Phoenix.Biped_Player:GetGameLogicBoolVariable")
        if not valid(fn) then log("monitor: GetGameLogicBoolVariable not found") return end
        local parts = {}
        fn:ForEachProperty(function(p)
            local cls = "?"
            pcall(function() cls = p:GetClass():GetFName():ToString() end)
            local sub = ""
            pcall(function() sub = " struct " .. p:GetStruct():GetFullName() end)
            parts[#parts + 1] = p:GetFName():ToString() .. ":" .. cls .. sub
        end)
        log("monitor: GetGameLogicBoolVariable params: " .. table.concat(parts, ", "))
    end)
    for _, path in ipairs({ "/Script/GameLogicRuntime.Name_GameLogicVarBool", "/Script/GameLogic.Name_GameLogicVarBool" }) do
        pcall(function()
            local st = StaticFindObject(path)
            if not valid(st) then return end
            local parts = {}
            st:ForEachProperty(function(p) parts[#parts + 1] = p:GetFName():ToString() end)
            log("monitor: " .. path .. " fields: " .. table.concat(parts, ", "))
        end)
    end
end
local function glBool(pawn, flag)
    if not valid(pawn) then return "-" end
    local shapes = glShape and { glShape } or { "ElementName", "Name", "VarName" }
    for _, field in ipairs(shapes) do
        local ok, r = pcall(function() return pawn:GetGameLogicBoolVariable({ [field] = FName(flag) }) end)
        if ok and r ~= nil then
            if not glShape then glShape = field log("monitor: GetGameLogicBoolVariable works with field " .. field) end
            return tostring(r)
        end
    end
    return "?"
end
local function focusedWidgets()
    local out = {}
    for _, w in ipairs(all("UMGFocusWidget")) do
        local ok, has = pcall(function() return w:HasFocus() end)
        if ok and has then out[#out + 1] = w end
    end
    return out
end
local function stateLine()
    local hostPc = nil
    pcall(function() hostPc = UEHelpers.GetGameplayStatics():GetPlayerController(UEHelpers.GetWorld(), 0) end)
    local hostPawn, guestPawn = get(hostPc, "Pawn"), HL_HER()
    local parts = {}
    for _, f in ipairs(FLAGS) do
        parts[#parts + 1] = f .. " " .. glBool(hostPawn, f) .. "/" .. glBool(guestPawn, f)
    end
    local fw = {}
    for _, w in ipairs(focusedWidgets()) do
        local n = name(w)
        fw[#fw + 1] = n:match("([^%.:]+)$") or n
    end
    local who = slotWho(addrOf(hostPawn), addrOf(guestPawn))
    return "slot " .. who .. " | flags host/guest: " .. table.concat(parts, ", ") .. " | UI focus: " .. (#fw > 0 and table.concat(fw, ", ") or "none")
end
local ev = { running = false, quiet = false, prevHeld = { 0, 0, 0, 0 }, conn = {}, wiz = {}, paused = nil,
             missing = {}, lastMark = {} }   -- v33 event log state (declared before the monitor uses it)
local monitorUntil, lastState = 0, nil
local monitorRunning = false
local function monitorTick()
    local ok, line = pcall(stateLine)
    line = ok and line or ("state error " .. tostring(line))
    if line ~= lastState then lastState = line log("monitor: " .. line) end
    if (session.joined or os.time() < monitorUntil) and not ev.quiet then
        after(1000, monitorTick)
    else
        monitorRunning = false
        log("monitor: stopped")
    end
end
local function startMonitor(seconds)
    monitorUntil = math.max(monitorUntil, os.time() + seconds)
    if not monitorRunning then
        monitorRunning = true
        discoverGameLogic()
        after(0, function() monitorTick() end)
    end
end
-- v33: test aids, so one run answers more.
--   Event log (EV lines, every 100 ms, changes only): each pad's presses from the native pad
--   watcher (XInput slot, button; for a button still held, which player controller sees it),
--   and what each wizard does: moving, falling, the animation montage playing, InUI, and
--   whether the game is paused. Reflected engine calls only (GetVelocity,
--   CharacterMovement:IsFalling, Mesh:GetAnimInstance():GetCurrentActiveMontage,
--   GameplayStatics:IsGamePaused, PlayerController:IsInputKeyDown); each is checked once
--   and reported if missing.
--   Pad mark: L3 + R3 together on any pad writes PADMARK with the pad and the state.
--   Ctrl+F10 brings the guest next to the host (same +150 X placement), stopping her motion.
--   Ctrl+F12 stops the probe's loops so a hot reload (Ctrl+F24, sent by run_tools.ps1) is safe. Hot reload only with
--   no guest present; Ctrl+Alt+L after a reload still finds and removes a guest.
local BTN = {
    { 0x1000, "A/Cross", "Gamepad_FaceButton_Bottom" }, { 0x2000, "B/Circle", "Gamepad_FaceButton_Right" },
    { 0x4000, "X/Square", "Gamepad_FaceButton_Left" }, { 0x8000, "Y/Triangle", "Gamepad_FaceButton_Top" },
    { 0x0100, "L1", "Gamepad_LeftShoulder" }, { 0x0200, "R1", "Gamepad_RightShoulder" },
    { 0x10000, "L2", "Gamepad_LeftTrigger" }, { 0x20000, "R2", "Gamepad_RightTrigger" },
    { 0x0040, "L3", "Gamepad_LeftThumbstick" }, { 0x0080, "R3", "Gamepad_RightThumbstick" },
    { 0x0010, "Start/Options", "Gamepad_Special_Right" }, { 0x0020, "Back/Share", "Gamepad_Special_Left" },
    { 0x0001, "Up", "Gamepad_DPad_Up" }, { 0x0002, "Down", "Gamepad_DPad_Down" },
    { 0x0004, "Left", "Gamepad_DPad_Left" }, { 0x0008, "Right", "Gamepad_DPad_Right" },
    { 0x40000, "LeftStick", nil }, { 0x80000, "RightStick", nil },
}
local function shortName(o)
    local n = name(o)
    return n:match("([^%.:]+)$") or n
end
local function noteMissing(what, ok)
    if ok then return end
    if not ev.missing[what] then ev.missing[what] = true log("EV note: " .. what .. " not available") end
end
local function wizState(pawn)
    if not valid(pawn) then return nil end
    local s = {}
    local okv, v = pcall(function() return pawn:GetVelocity() end)
    noteMissing("GetVelocity", okv and v ~= nil)
    if okv and v then
        local okx, sp = pcall(function() return math.sqrt(v.X * v.X + v.Y * v.Y) end)
        if okx then s.moving = sp > 30 end
    end
    local cm = get(pawn, "CharacterMovement")
    noteMissing("CharacterMovement", valid(cm))
    if valid(cm) then
        local ok, f = pcall(function() return cm:IsFalling() end)
        noteMissing("IsFalling", ok)
        if ok then s.falling = f end
    end
    -- v34: the montage read is gone; in probe 35 it never named a montage for either wizard
    s.inUI = glBool(pawn, "InUI")
    return s
end
local WIZ_KEYS = { "moving", "falling", "inUI" }
local function evWizard(tag, pawn)
    local now = wizState(pawn)
    local prev = ev.wiz[tag]
    if now and prev then
        for _, k in ipairs(WIZ_KEYS) do
            if now[k] ~= nil and now[k] ~= prev[k] then log("EV " .. tag .. " " .. k .. " " .. tostring(now[k])) end
        end
    elseif now and not prev then
        log(string.format("EV %s present: moving %s falling %s inUI %s", tag, tostring(now.moving),
            tostring(now.falling), tostring(now.inUI)))
    elseif prev and not now then
        log("EV " .. tag .. " gone")
    end
    ev.wiz[tag] = now
end
local function seenBy(keyName)
    local who = {}
    local hostPc = nil
    pcall(function() hostPc = UEHelpers.GetGameplayStatics():GetPlayerController(UEHelpers.GetWorld(), 0) end)
    for _, pair in ipairs({ { "host", hostPc }, { "guest", created } }) do
        if valid(pair[2]) then
            local ok, d = pcall(function() return pair[2]:IsInputKeyDown({ KeyName = FName(keyName) }) end)
            if ok and d then who[#who + 1] = pair[1] end
        end
    end
    return #who > 0 and table.concat(who, "+") or "nobody"
end
local function evPads()
    if not nativeQuiet("hl_padlog_read") then return end
    local f = io.open("ue4ss/Mods/HLSplitProbe/pad_now.txt", "r")
    if not f then return end
    for line in f:lines() do
        local i, c, pr, he = line:match("^(%d) (%-?%d+) (%-?%d+) (%-?%d+)$")
        if i then
            i, c, pr, he = math.tointeger(tonumber(i)), tonumber(c), math.tointeger(tonumber(pr)), math.tointeger(tonumber(he))
            local slot = i + 1
            if ev.conn[slot] ~= nil and ev.conn[slot] ~= c then log("EV pad" .. i .. (c == 1 and " connected" or " disconnected")) end
            ev.conn[slot] = c
            local parts = {}
            for _, b in ipairs(BTN) do
                if pr & b[1] ~= 0 then
                    if b[3] and he & b[1] ~= 0 then
                        parts[#parts + 1] = "+" .. b[2] .. " (held, seen by " .. seenBy(b[3]) .. ")"
                    else
                        parts[#parts + 1] = "+" .. b[2]
                    end
                elseif b[3] == nil and ev.prevHeld[slot] & b[1] ~= 0 and he & b[1] == 0 then
                    parts[#parts + 1] = "-" .. b[2]
                end
            end
            if #parts > 0 then log("EV pad" .. i .. " " .. table.concat(parts, " ")) end
            if pr & 0xC0 ~= 0 and he & 0xC0 == 0xC0 and os.clock() - (ev.lastMark[slot] or -10) > 1 then
                ev.lastMark[slot] = os.clock()
                log("PADMARK pad" .. i .. " | " .. stateLine())
            end
            ev.prevHeld[slot] = he
        end
    end
    f:close()
end
local function evTick()
    if not ev.running or ev.quiet then ev.running = false return end
    pcall(evPads)
    pcall(function()
        evWizard("host", hostPawnNow())
        evWizard("guest", HL_HER())
        local ok, p = pcall(function() return UEHelpers.GetGameplayStatics():IsGamePaused(UEHelpers.GetWorld()) end)
        if ok and p ~= ev.paused then
            if ev.paused ~= nil then log("EV paused " .. tostring(p)) end
            ev.paused = p
        end
    end)
    after(100, evTick)
end
local function evStart()
    ev.quiet = false
    if ev.running then return end
    sessionNative("hl_padlog_start")
    ev.running = true
    log("EV log started (pads every 8 ms in the native watcher, wizards every 100 ms); L3+R3 on a pad marks")
    after(100, evTick)
end
local function placeNearHost(tag)
    local gp, hp = HL_HER(), hostPawnNow()
    if not valid(gp) or not valid(hp) then log("place " .. tag .. ": refused, guest or host wizard missing") return end
    pcall(function() get(gp, "CharacterMovement"):StopMovementImmediately() end)
    local at, how = hud.beside(gp, hp, 20)
    local ok = gp:K2_SetActorLocationAndRotation(at, hp:K2_GetActorRotation(), false, {}, true)
    log("place " .. tag .. ": " .. tostring(ok) .. ", " .. how)
end
RegisterKeyBind(Key.F10, { ModifierKey.CONTROL }, function() onGameThread(function() placeNearHost("Ctrl+F10") end) end)
RegisterKeyBind(Key.F12, { ModifierKey.CONTROL }, function()
    ev.quiet = true
    pads.stop = true
    monitorUntil = 0
    log("QUIET: the probe's loops stop within a second; a hot reload is safe once no guest is present (joined: " .. tostring(session.joined) .. ")")
end)
-- v34: Ctrl+F11 switches the tick scope off or on while she is joined (compare in one run;
-- also a recovery if the scope misbehaves). Off: the host holds the slot for everything.
RegisterKeyBind(Key.F11, { ModifierKey.CONTROL }, function()
    onGameThread(function()
        if not session.joined or not valid(created) then log("scope toggle: no guest") return end
        if session.scope then scopeDisable("Ctrl+F11") else scopeEnable() end
        sessionNative("hl_scope_status")
    end)
end)
local savedFocus = {}
local function markState(tag)
    onGameThread(function()
        discoverGameLogic()
        savedFocus = focusedWidgets()
        log("MARK " .. tag .. ": " .. stateLine() .. " (recorded " .. #savedFocus .. " focused UI widget(s))")
        startMonitor(20)
        evStart()
        pcall(census, "mark " .. tag)
    end)
end
-- v34b: Ctrl+F5 switches the engine's parallel animation work off and on. With it off, each
-- skeletal mesh's animation update and evaluation run inside its own component update on the
-- game thread, so the tick scope covers her animation too. Probe 36: with the scope on, her
-- body still moved only when the host jumped, and her own presses changed nothing.
-- Owner: this probe. Rollback: the values read before the first change are written back on
-- the next Ctrl+F5 and when she leaves.
local ANIM_CVARS = { "a.ParallelAnimUpdate", "a.ParallelAnimEvaluation" }
local animOriginal = nil
local function cvarRead(n)
    local v = nil
    pcall(function() v = sessionKsl():GetConsoleVariableIntValue(n) end)
    return v
end
local function cvarWrite(n, v)
    local hostPc = nil
    pcall(function() hostPc = UEHelpers.GetGameplayStatics():GetPlayerController(UEHelpers.GetWorld(), 0) end)
    local ok, e = pcall(function() sessionKsl():ExecuteConsoleCommand(UEHelpers.GetWorld(), n .. " " .. tostring(v), hostPc) end)
    return ok, e
end
local function animValues()
    local parts = {}
    for _, n in ipairs(ANIM_CVARS) do parts[#parts + 1] = n .. " " .. tostring(cvarRead(n)) end
    return table.concat(parts, ", ")
end
local function animRestore(tag)
    if not animOriginal then return end
    for _, n in ipairs(ANIM_CVARS) do
        if animOriginal[n] ~= nil then cvarWrite(n, animOriginal[n]) end
    end
    animOriginal = nil
    log("ANIM restored (" .. tag .. "): " .. animValues())
end
RegisterKeyBind(Key.F5, { ModifierKey.CONTROL }, function()
    onGameThread(function()
        if animOriginal then animRestore("Ctrl+F5") return end
        animOriginal = {}
        for _, n in ipairs(ANIM_CVARS) do animOriginal[n] = cvarRead(n) end
        log("ANIM before: " .. animValues())
        for _, n in ipairs(ANIM_CVARS) do
            local ok, e = cvarWrite(n, 0)
            if not ok then log("ANIM " .. n .. " failed: " .. tostring(e)) end
        end
        log("ANIM parallel animation off: " .. animValues() .. " | " .. stateLine())
    end)
end)
-- v34c: Ctrl+F6 switches to the inverse mode and back. Inverse: "the player" slot holds the
-- GUEST by default and the host only during his own updates (the same native switch with the
-- roles swapped). Probes 32/34 (guest held the slot throughout) had both wizards moving with
-- their own pads, the host sometimes falling in place; probe 36 (host by default, guest in her
-- own updates) left her unable to act. Precondition: she is joined. Each slot write is checked
-- through GetTheBipedPlayer() and undone if it disagrees. Leave ends the mode.
RegisterKeyBind(Key.F6, { ModifierKey.CONTROL }, function()
    onGameThread(function()
        if not session.joined or not valid(created) then log("inverse: no guest") return end
        local ha, ga = addrOf(get(hostController(), "Pawn")), addrOf(HL_HER())
        if ha == 0 or ga == 0 then log("inverse: a wizard is missing") return end
        scopeDisable("Ctrl+F6")
        local want, from = session.inverse and ha or ga, session.inverse and ga or ha
        nativeIn(from, from, want)
        sessionNative("hl_slot_write")
        if addrOf(slotHolder()) ~= want then
            nativeIn(want, want, from)
            sessionNative("hl_slot_write")
            log("inverse: slot write not confirmed by GetTheBipedPlayer(); left as before")
        else
            session.inverse = not session.inverse
        end
        scopeEnable()
        log("INVERSE " .. (session.inverse and "on: slot holds the guest by default, the host during his own updates"
            or "off: slot holds the host by default, the guest during her own updates") .. " | " .. stateLine())
    end)
end)
-- v35: Ctrl+F7 watches the slot for 5 s (press action buttons meanwhile), then a census
RegisterKeyBind(Key.F7, { ModifierKey.CONTROL }, function()
    onGameThread(function()
        if watchStart("Ctrl+F7") then
            after(5000, function() watchStop("Ctrl+F7 +5s") census("after Ctrl+F7 watch") end)
        end
    end)
end)
RegisterKeyBind(Key.F8, { ModifierKey.CONTROL }, function() markState("manual") end)
-- v32: Ctrl+F9 gives "the player" slot to the host by hand (recovery if he cannot move)
RegisterKeyBind(Key.F9, { ModifierKey.CONTROL }, function()
    onGameThread(function()
        slotToHost("manual", session.guestAddr or addrOf(HL_HER()))
        sessionNative("hl_slot_status")
        log("SLOT manual | " .. stateLine())
    end)
end)
sessionHooks.beforeJoin = function() if HL_EVENTS then markState("before join") end end
sessionHooks.afterLeave = function() onGameThread(function() animRestore("leave") if HL_EVENTS then startMonitor(20) end end) end

RegisterKeyBind(Key.Y, { ModifierKey.CONTROL }, runSequence)
RegisterKeyBind(Key.U, { ModifierKey.CONTROL }, function()
    onGameThread(function() snapshot("manual", true) end)
end)

-- v36: live console (developer tool). Every 200 ms the probe looks at hl_cmd.lua in its mod
-- folder. A new command (first line "-- id <n>", n above the last one run) is loaded as Lua and
-- run on the game thread; what it returns, anything it prints with HL.say, and any error go to
-- hl_out.txt under the same id. tools/hl.py writes commands and reads answers. Commands see the
-- table HL (the probe's own helpers) and UE4SS's globals. Nothing runs unless a file is put there.
HL = {
    log = log, valid = valid, name = name, get = get, call = call, all = all, addr = addrOf,
    session = session, menu = menu, padsOf = pads, native = sessionNative, quiet = nativeQuiet, after = after,
    short = shortName, owner = ownerOf, census = census, state = stateLine, mark = markState,
    watchStart = watchStart, watchStop = watchStop, scopeOn = scopeEnable, scopeOff = scopeDisable,
    slotToHost = slotToHost, slotHolder = slotHolder, nativeIn = writeNativeIn, near = placeNearHost,
    leave = function() requestLeave() end,
    guest = function() return created end, host = hostController,
    out = {},
}
HL.gear = gear
HL.ui = hud
HL.hud = function(on) hud.enabled = on return on end
HL.halves = function(on) light.halves = on return on end   -- from the next time the light goes on
HL.light = function(on) light.enabled = on if on then lightOn("by hand") else lightOff("by hand") end return light.on end
HL.evOn, HL.evOff, HL.toHost, HL.managers = evEnable, evDisable, ownershipToHost, menuManagers
-- mode: nil or "full" = updates, events and lookups scoped from the first frame;
-- "inverse" = the v34d join (slot left to her); "old" = the v34 join
function HL.join(mode)
    if session.joined or session.busy then return "busy or joined" end
    mode = mode or "full"
    session.joinInverse, session.joinFull = mode == "inverse", mode == "full"
    session.watchJoin = false
    markState("before join")
    if mode == "full" then keeperStart() end
    sessionJoin()
    return "joining"
end
function HL.say(...)
    local p = {}
    for i = 1, select("#", ...) do p[#p + 1] = tostring((select(i, ...))) end
    HL.out[#HL.out + 1] = table.concat(p, " ")
end
-- Synthetic pads (native hl_fake_pads). HL.pad(slot, {b = buttons, lt, rt, lx, ly, rx, ry})
-- sets a slot; HL.press(slot, "A", ms) holds a button for ms and releases it.
HL.BTN = { Up = 1, Down = 2, Left = 4, Right = 8, Start = 0x10, Back = 0x20, L3 = 0x40, R3 = 0x80,
           L1 = 0x100, R1 = 0x200, A = 0x1000, B = 0x2000, X = 0x4000, Y = 0x8000 }
HL.pads = {}
function HL.pad(slot, st)
    HL.pads[slot] = st or HL.pads[slot] or {}
    local lines = {}
    for i, p in pairs(HL.pads) do
        lines[#lines + 1] = string.format("%d 1 %d %d %d %d %d %d %d", i, p.b or 0, p.lt or 0, p.rt or 0,
            p.lx or 0, p.ly or 0, p.rx or 0, p.ry or 0)
    end
    writeNativeIn(table.concat(lines, "\n") .. "\n")
    nativeQuiet("hl_fake_pads")
end
-- address of a reflected property inside an object (nil if it has none of that name)
function HL.propAddr(o, name)
    local c, off = o:GetClass(), nil
    while valid(c) and not off do
        c:ForEachProperty(function(p) if p:GetFName():ToString() == name then off = p:GetOffset_Internal() end end)
        c = c:GetSuperStruct()
    end
    return off and (addrOf(o) + off) or nil
end
-- who writes 4 bytes at an address, for ms (result in watch_out.txt)
function HL.watchAddr(a, ms)
    writeNativeIn(string.format("%.0f\n", a))
    local r = sessionNative("hl_addr_watch")
    after(ms, function() sessionNative("hl_watch_stop") end)
    return r
end
-- events on each wizard's objects for ms (trace_out.txt); names come from HL.functionMap()
function HL.traceFor(ms)
    local r = sessionNative("hl_trace_start")
    after(ms, function() sessionNative("hl_trace_stop") end)
    return r
end
function HL.functionMap()
    local f, n = io.open("ue4ss/Mods/HLSplitProbe/function_map.txt", "w"), 0
    ForEachUObject(function(o)
        local ok, c = pcall(function() return o:GetClass():GetFName():ToString() end)
        if ok and (c == "Function" or c == "DelegateFunction" or c == "SparseDelegateFunction") then
            n = n + 1
            f:write(string.format("%.0f %s\n", o:GetAddress(), (o:GetFullName():gsub("^%S+ ", ""))))
        end
    end)
    f:close()
    return n .. " functions"
end
-- tests: fixed roles (real slots), or nothing for the normal choice
function HL.padRoles(h, g) pads.fixed = h and { h, g } or nil padRoles(session.joined) end
function HL.padsOff() HL.pads = {} return sessionNative("hl_fake_pads_off") end
function HL.press(slot, what, ms)
    local p = HL.pads[slot] or {}
    HL.pads[slot] = p
    if what == "L2" then p.lt = 255 elseif what == "R2" then p.rt = 255 else p.b = (p.b or 0) | HL.BTN[what] end
    HL.pad(slot, p)
    after(ms or 150, function()
        if what == "L2" then p.lt = 0 elseif what == "R2" then p.rt = 0 else p.b = p.b & ~HL.BTN[what] end
        HL.pad(slot, p)
    end)
end
function HL.stick(slot, x, y, ms, right)
    local p = HL.pads[slot] or {}
    HL.pads[slot] = p
    local kx, ky = right and "rx" or "lx", right and "ry" or "ly"
    p[kx], p[ky] = math.floor(x * 32000), math.floor(y * 32000)
    HL.pad(slot, p)
    if ms then after(ms, function() p[kx], p[ky] = 0, 0 HL.pad(slot, p) end) end
end
-- What each wizard's state machine is doing now, by the game's own names.
function HL.leaves()
    local hostPawn, guestPawn = hostPawnNow(), HL_HER()
    local res = { host = {}, guest = {}, other = 0 }
    for _, cls in ipairs({ "BTS_Biped_TopLevel_C", "BTS_BipedUpper_TopLevel_C" }) do
        for _, s in ipairs(all(cls)) do
            local o = nil
            pcall(function() o = s:GetActorOwner() end)
            local a = addrOf(o)
            local who = a ~= 0 and (a == addrOf(hostPawn) and "host" or a == addrOf(guestPawn) and "guest") or nil
            if who then
                local leaf = "?"
                pcall(function() leaf = s:GetActiveLeafNodeName():ToString() end)
                table.insert(res[who], (cls:find("Upper") and "upper=" or "body=") .. leaf)
            else res.other = res.other + 1 end
        end
    end
    return "host " .. table.concat(res.host, " ") .. " | guest " .. table.concat(res.guest, " ") .. " | other " .. res.other
end
do
    local dir, last = "ue4ss/Mods/HLSplitProbe/", 0
    local function write(id, text)
        local f = io.open(dir .. "hl_out.txt", "w")
        if f then f:write("-- id " .. id .. "\n" .. text .. "\n-- end\n") f:close() end
    end
    local function poll()
        local f = io.open(dir .. "hl_cmd.lua", "r")
        if f then
            local first = f:read("l") or ""
            local id = math.tointeger(tonumber(first:match("^%-%- id (%d+)") or "0")) or 0
            local body = id > last and f:read("a") or nil
            f:close()
            if body then
                last = id
                HL.out = {}
                local fn, err = load(body, "cmd" .. id, "t")
                local res
                if not fn then res = "LOAD ERROR " .. tostring(err)
                else
                    local ok, r = pcall(fn)
                    if ok then if r ~= nil then HL.say(r) end else HL.say("ERROR " .. tostring(r)) end
                    res = table.concat(HL.out, "\n")
                end
                write(id, res)
            end
        end
        after(200, poll)
    end
    -- commands left from an earlier run are not replayed
    local f = io.open(dir .. "hl_cmd.lua", "r")
    if f then
        last = math.tointeger(tonumber((f:read("l") or ""):match("^%-%- id (%d+)") or "0")) or 0
        f:close()
    end
    if HL_DEV then after(1000, poll) end
end

-- for the log: what the native part (dlls/main.dll) has corrected so far
sessionNative("hl_shader_status", SHADER_NATIVE)

if pc.start() then menu.save() end

-- the pad guard goes on at load: a pad plugged in later must not be able to crash the game
after(500, function() sessionNative("hl_pad_guard") pads.start() end)
after(600, hud.partsWatch)

-- Tailscale P2P Online Co-op Bridge (keeps 100% of Split Screen v115 + adds Full-Screen P2P over Tailscale)
HL_P2P = { active = false, fullscreen = true }
HL_P2P_API = {
    joinP2P = function()
        HL_P2P.active = true
        HL_P2P.fullscreen = true
        session.joinFull = true
        sessionJoin()
    end,
    leaveP2P = function()
        HL_P2P.active = false
        sessionLeave()
    end,
    isJoined = function() return session.joined == true and valid(HL_HER()) end,
    isBusy = function() return session.busy == true end,
    getHostPawn = function() return hostPawnNow() end,
    getHostPC = function() return hostController() end,
    getGuestPawn = function() return HL_HER() end,
    getGuestPC = function() return created end,
    getGuestFace = function() return gear.face end,
    setGuestFace = function(faceId) return gear.be(faceId) end,
    setGuestName = function(first, last) gear.call(first, last) end,
    setFullscreen = function(on) HL_P2P.fullscreen = (on ~= false) end,
}
pcall(function()
    local bridge = require("p2p_bridge")
    if bridge and bridge.start then bridge.start(HL_P2P_API) end
end)

log(not HL_DEV and "loaded v115 (player's copy; Start on another controller joins, held 2 s it leaves; both sticks held 1 s, or F1: the menu)"
    or "loaded v115 (test copy; her Start button joins, held 2 s it leaves; both sticks held 1 s, or F1: the menu; Ctrl+F1: her character creator; live console on; timers on the game thread: " .. tostring(GT_DELAY) .. "). Ctrl+F8 marks and starts the event log (L3+R3 on a pad also marks). Ctrl+G joins the guest (slot: host by default, guest during her own updates; PlayStation pad drives the host), Ctrl+L makes her leave; Ctrl+F11 tick scope off/on; Ctrl+F5 parallel animation off/on; Ctrl+F6 inverse mode (guest by default, host in his own updates); Ctrl+H joins in inverse mode from the start; joins watch the slot 7 s; Ctrl+F7 watches it 5 s; Ctrl+F9 slot to the host by hand, Ctrl+F10 brings her next to the host, Ctrl+F12 quiet before a hot reload (Ctrl+R); Ctrl+F5 focus A (GameOnly guest), Ctrl+F6 focus B (all users to viewport), Ctrl+F7 give UI focus back, Ctrl+F8 mark. Ctrl+K runs own-pad-per-player (pad report, per-player keys, focus fix at +24 s), Ctrl+I the view-only sequence, Ctrl+J reports the pads. Ctrl+Y runs the create/remove sequence, Ctrl+U writes one snapshot.")
