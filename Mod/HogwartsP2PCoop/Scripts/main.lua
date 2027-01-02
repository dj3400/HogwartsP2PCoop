-- HogwartsP2PCoop v0.5 (UE4SS 3.0.1) - 1-4 Player Peer-to-Peer Co-op Mod
-- P2P Multiplayer First! (Ghost is strictly optional for solo testing only.)
-- Hotkeys:
--   F4  : Antigravity spell/effect on aimed/nearest target (synced to peers)
--   F5  : Teleport to Peer 1 (or summon Ghost in solo test)
--   F6  : [Solo Test Only] Toggle Ghost UDP peer ON / OFF (Host only)
--   F7  : [Solo Test Only] Cycle Ghost mode (follow -> orbit -> mirror)
--   F8  : Toggle Host / Join Overlay (handled globally by Network\overlay.py)
--   F9  : Log live P2P status & diagnostics to %LOCALAPPDATA%\HogwartsP2PCoop\mod.log
--   F10 : [Solo Test Only] Toggle Ghost Combat Assist ON / OFF
--   F11 : Rennervate Party Revive / Heal ping to co-op teammates
local ipc = require("ipc")
local app = require("appearance")
local remote = require("remote_player")
local sync = require("coop_sync")
local antigrav = require("antigravity_spell")

ipc.resetLog()
ipc.log("HogwartsP2PCoop v0.5 initializing...")

local function valid(o) return o ~= nil and o:IsValid() end

local pcCache = nil
local function getLocalPawn()
  if not valid(pcCache) then pcCache = FindFirstOf("PlayerController") end
  if not valid(pcCache) then return nil end
  local p = nil
  pcall(function() p = pcCache.Pawn end)
  return valid(p) and p or nil
end

local function isInWorld(pawn)
  if not valid(pawn) then return false end
  local okm, mode = pcall(function() return pawn.CharacterMovement.MovementMode end)
  if not (okm and mode ~= nil and mode ~= 0) then return false end
  local okh, hidden = pcall(function() return pawn.bHidden end)
  if not okh or hidden then return false end
  local okl, loc = pcall(function() return pawn:K2_GetActorLocation() end)
  if not (okl and loc) then return false end
  return (math.abs(loc.X) + math.abs(loc.Y)) > 2000
end

local lastWorldAddr = nil
local lastLookText = nil
local lastLookShape = nil
local lastLookCheck = 0
local inWorldReported = false
local lastMeta = nil
local lastOverlayCmdSeq = 0
local tickCount = 0

local function trimLine(s)
  if not s then return nil end
  local t = tostring(s):gsub("^%s+", ""):gsub("%s+$", "")
  return t ~= "" and t or nil
end

local function fileExists(p)
  if not p then return false end
  local f = io.open(p, "r")
  if f then f:close(); return true end
  return false
end

local function getOverlayScriptPath()
  local ok, info = pcall(debug.getinfo, 1, "S")
  if ok and info and info.source then
    local src = tostring(info.source):gsub("^@", ""):gsub("/", "\\")
    local modDir = src:match("^(.*)\\Scripts\\[^\\]+$")
    if modDir then
      local p = modDir .. "\\Network\\overlay.py"
      if fileExists(p) then return p end
    end
  end
  local saved = trimLine(ipc.readFile("overlay_path.txt"))
  if fileExists(saved) then return saved end
  return nil
end

local function getPythonwExe()
  local saved = trimLine(ipc.readFile("pythonw_path.txt"))
  if fileExists(saved) then return '"' .. saved .. '"' end
  return "pythonw"
end

local function launchOverlayProcess(hidden)
  local scriptPath = getOverlayScriptPath()
  if not scriptPath then
    ipc.log("Overlay script Network\\overlay.py not found (checked Scripts\\..\\Network and overlay_path.txt)")
    return false
  end
  local pyw = getPythonwExe()
  local flags = hidden and "--hidden --watch-game" or "--watch-game"
  local cmd = 'start "" ' .. pyw .. ' "' .. scriptPath .. '" ' .. flags
  ipc.log("Launching in-game F8 overlay: " .. cmd)
  pcall(os.execute, cmd)
  return true
end

local function jesc(s)
  return tostring(s or ""):gsub("\\", "\\\\"):gsub('"', '\\"')
end

local function writeModStatus(state)
  local summary = remote.getSummary()
  local peerJson = {}
  for _, p in ipairs(summary) do
    peerJson[#peerJson + 1] = string.format(
      '{"pid":%d,"name":"%s","is_ghost":%s,"ghost_mode":"%s","ready":%s,"head_valid":%s,'
        .. '"pieces_shown":%d,"pieces_total":%d,"playing":"%s","casts_played":%d,"lumos":%d,"pos":[%.1f,%.1f,%.1f]}',
      p.pid, jesc(p.name), tostring(p.is_ghost), jesc(p.ghost_mode),
      tostring(p.ready), tostring(p.head_valid), p.pieces_shown, p.pieces_total,
      jesc(p.playing), p.casts_played, p.lumos, p.x, p.y, p.z
    )
  end
  local json = string.format(
    '{"mod_version":"0.5","in_world":%s,"level":"%s","local_pos":[%.1f,%.1f,%.1f],'
      .. '"look_ready":%s,"casts_sent":%d,"dmg_applied":%d,"enemy_ok":%d,'
      .. '"daemon_role":"%s","daemon_ghost":%d,"ghost_mode":"%s","combat":%d,'
      .. '"peers":[%s],"timestamp":%d}\n',
    tostring(inWorldReported), jesc(state and state.level or ""),
    state and state.x or 0, state and state.y or 0, state and state.z or 0,
    tostring(lastLookText ~= nil), sync.castsSent, sync.dmgApplied,
    state and state.enemy_ok or 0,
    jesc(lastMeta and lastMeta.role or "offline"),
    lastMeta and lastMeta.ghost or 0,
    jesc(lastMeta and lastMeta.ghost_mode or "off"),
    lastMeta and lastMeta.combat or 0,
    table.concat(peerJson, ","),
    os.time()
  )
  ipc.writeAtomic("mod_status.json", json)
end

local function teleportToFirstPeer(source)
  local pos, name, isGhost = remote.getFirstPeerPos()
  if isGhost or not pos then
    ipc.sendCommand("summon_ghost")
  else
    local pawn = getLocalPawn()
    if valid(pawn) then
      local target = { X = pos.X + 150, Y = pos.Y, Z = pos.Z + 110 }
      pcall(function() pawn:K2_TeleportTo(target, pawn:K2_GetActorRotation()) end)
      ipc.log(tostring(source or "TP") .. ": teleported to peer " .. tostring(name))
    end
  end
end

local function registerHotkeys()
antigrav.initHooks()
  if not RegisterKeyBind then return end
  pcall(function()
    RegisterKeyBind(Key.F5, function()
      ExecuteInGameThread(function() teleportToFirstPeer("F5") end)
    end)
    RegisterKeyBind(Key.F6, function()
      ExecuteInGameThread(function() ipc.sendCommand("toggle_ghost") end)
    end)
    RegisterKeyBind(Key.F7, function()
      ExecuteInGameThread(function() ipc.sendCommand("cycle_ghost_mode") end)
    end)
    RegisterKeyBind(Key.F8, function()
      ExecuteInGameThread(function()
        if ipc.isOverlayAlive() then
          ipc.sendOverlayToggle("toggle")
        else
          launchOverlayProcess(false)
        end
      end)
    end)
    RegisterKeyBind(Key.F9, function()
      ExecuteInGameThread(function()
        local summary = remote.getSummary()
        ipc.log(string.format(
          "F9 STATUS: in_world=%s daemon=%s ghost=%s combat=%d peers=%d casts_sent=%d dmg_applied=%d",
          tostring(inWorldReported),
          tostring(lastMeta and lastMeta.role or "offline"),
          tostring(lastMeta and lastMeta.ghost_mode or "off"),
          lastMeta and lastMeta.combat or 0,
          #summary, sync.castsSent, sync.dmgApplied
        ))
        for _, p in ipairs(summary) do
          ipc.log(string.format(
            "  peer %d (%s): ready=%s pieces=%d/%d anim=%s lumos=%d casts=%d pos=(%.0f,%.0f,%.0f)",
            p.pid, p.name, tostring(p.ready), p.pieces_shown, p.pieces_total,
            p.playing, p.lumos, p.casts_played, p.x, p.y, p.z
          ))
        end
      end)
    end)
    RegisterKeyBind(Key.F10, function()
      ExecuteInGameThread(function() ipc.sendCommand("toggle_combat") end)
    end)
    RegisterKeyBind(Key.F11, function()
      ExecuteInGameThread(function() ipc.sendCommand("revive_party") end)
    end)
    if Key.Q then
      RegisterKeyBind(Key.Q, function()
        ExecuteInGameThread(function()
          if inWorldReported then
            sync.emitProtego()
          end
        end)
      end)
    end
    ipc.log("Hotkeys bound: Q=Protego Sync, F5=Summon/TP, F6=Toggle Ghost, F7=Ghost Mode, F8=Host/Join Overlay, F9=Status, F10=Combat Assist, F11=Revive Party")
  end)
end

registerHotkeys()
antigrav.initHooks()

-- Auto-start the F8 overlay hidden in the background when Hogwarts Legacy loads the mod
if not ipc.isOverlayAlive() then
  launchOverlayProcess(true)
end

local tickPending = false
local lastTickErr = nil
LoopAsync(33, function()
  if tickPending then return false end
  tickPending = true
  ExecuteInGameThread(function()
    local okTick, errTick = pcall(function()
      tickCount = tickCount + 1
      local pawn = getLocalPawn()
      local worldReady = isInWorld(pawn)

      if not worldReady then
        if inWorldReported then
          inWorldReported = false
          antigrav.clearAll()
          remote.clearAll()
          sync.writeLocalState({
            x = 0, y = 0, z = 0, pitch = 0, yaw = 0, roll = 0,
            speed = 0, vz = 0, mode = 0, flying = 0, lumos = 0, hp = 100, alive = 1,
            in_world = 0, level = "", quest = "", enemy_ok = 0, enemy_x = 0, enemy_y = 0, enemy_z = 0,
          })
          ipc.log("Left playable world (menu/loading) - cleared remote peers")
        end
        if tickCount % 30 == 0 then
          writeModStatus(nil)
        end
        return
      end

      local world = nil
      pcall(function() world = pawn:GetWorld() end)
      if not valid(world) then return end

      local worldAddr = nil
      pcall(function() worldAddr = world:GetAddress() end)
      if lastWorldAddr and worldAddr and lastWorldAddr ~= worldAddr then
        ipc.log("World transition detected - rebuilding remote peers")
        antigrav.clearAll()
        remote.clearAll()
      end
      lastWorldAddr = worldAddr

      if not inWorldReported then
        inWorldReported = true
        ipc.log("Player entered playable world! Level=" .. tostring(world:GetFName():ToString()))
      end

      -- 1. Export local player state & camera (30 Hz, crash-free UE4SS cadence)
      local state = sync.readLocalState(pawn, os.clock(), pcCache)
      sync.writeLocalState(state)

      -- 2. Read remote peers, casts, and sync smoothly
      local meta, peerList = ipc.readPeersState()
      if meta then lastMeta = meta end
      local castsMap = ipc.readPeersCasts()
      remote.syncTick(world, peerList, castsMap, lastLookText, os.time())
      antigrav.tick(0.0333, world, pawn)

      if tickCount % 5 == 0 then
        local nowClk = os.clock()
        local role = lastMeta and lastMeta.role or "offline"
        local dmgMap = ipc.readPeersDmg()
        if dmgMap then sync.processIncomingDamage(pawn, dmgMap) end
        local revMap = ipc.readPeersRevive()
        if revMap then sync.processIncomingRevive(pawn, revMap) end
        -- Sync nearby enemies (Host exports -> Guests reconcile HP/ragdoll/pos) + enemy aggro toward Ghost/Peers!
        if role == "host" then
          sync.exportNearbyEnemies(pawn, nowClk)
        elseif role == "join" then
          local enList = ipc.readPeersEnemies()
          if enList then sync.applyIncomingEnemies(pawn, enList) end
          sync.syncWorldAndQuestFromPeers(peerList, role, nowClk)
        end
        sync.syncEnemyAggro(pawn, remote.getPeerActors(), nowClk)
        local oseq, oact = ipc.readOverlayCommand()
        if oseq and oseq ~= lastOverlayCmdSeq then
          lastOverlayCmdSeq = oseq
          if oact == "teleport_peer" then
            teleportToFirstPeer("Overlay")
          end
        end
      end

      -- 3. Slow periodic tasks (~1 Hz)
      if tickCount % 30 == 0 then
        local now = os.time()
        pcall(sync.ensureWandHooks, pawn)
        if (not lastLookText) or (now - lastLookCheck >= 5) then
          lastLookCheck = now
          local look = app.readLook(pawn)
          if look and look ~= lastLookText then
            local shape = app.lookShape(look)
            if shape ~= lastLookShape then
              lastLookText = look
              lastLookShape = shape
              ipc.writeAtomic("local.look", look)
              ipc.log("Exported local character look (" .. select(2, look:gsub("\n", "")) .. " lines)")
            end
          end
        end
        writeModStatus(state)
      end
    end)
    if not okTick and tostring(errTick) ~= lastTickErr then
      lastTickErr = tostring(errTick)
      ipc.log("TICK ERROR: " .. lastTickErr)
    end
    tickPending = false
  end)
  return false
end)

ipc.log("HogwartsP2PCoop v0.5 loaded and waiting for player to enter world.")
