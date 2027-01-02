-- ============================================================================
-- p2p_bridge.lua - Tailscale P2P Online Co-op Bridge for HLSplitProbe v115
-- ============================================================================
-- Converts HLSplitProbe's local Split-Screen Co-op (real 2nd Biped_Player,
-- Character Creator, "Play as" 32+ NPCs, full wand/broom/combat/streaming)
-- into Full-Screen Peer-to-Peer Online Co-op over Tailscale / LAN UDP!
--
-- Everything in HLSplitProbe v115 stays intact:
--   - Local split-screen still works normally when no P2P peer is connected.
--   - When a remote Tailscale peer connects via the F8 Overlay, Player 2's
--     real Biped_Player joins in Full-Screen P2P Mode (no split viewport,
--     no controller/keyboard hijack) and is driven smoothly by the remote peer.
-- ============================================================================

local ipc         = require("ipc")
local app         = require("appearance")
local sync        = require("coop_sync")
local spellAssets = require("spell_assets")
local spellRep    = require("spell_replication")
local antigrav    = require("antigravity_spell")

local M = {}

local TICK_MS         = 33   -- ~30 Hz
local MISS_LIMIT      = 90   -- ~3 seconds grace period before auto-leaving P2P guest
local JOIN_COOLDOWN_S = 5.0  -- Wait between P2P join attempts

local api             = nil
local started         = false
local tickPending     = false
local tickCount       = 0
local inWorldReported = false
local lastWorldAddr   = nil
local lastMeta        = nil
local lastOverlaySeq  = 0
local lastJoinAttempt = 0
local peerMissTicks   = 0
local lastTickErr     = nil
local activePeerPid   = nil
local activePeerName  = nil
local activePeerFace  = nil
local activePeerPos   = nil
local activePeerYaw   = 0.0
local activePeerGhost = false
local activePeerGMode = ""
local activeGuestCrouch = 0
local activeMontagePath = ""
local activeMontageObj  = nil
local activeMontagePos  = 0.0
local castClipIndex     = 0
local lastCastSeq     = 0
local castsPlayed     = 0

-- Proxy record passed to spell_replication.lua so remote casts fire from HL_HER()'s WandSocket
local castProxyRec    = {
  pid        = 1,
  head       = nil,
  wandSocket = "WandSocket",
  pos        = { X = 0, Y = 0, Z = 0 },
  yaw        = 0.0,
  flashTicks = 0,
  utilTicks  = 0,
  protegoTicks = 0,
}

local function valid(o)
  if o == nil then return false end
  local ok, r = pcall(function() return o:IsValid() end)
  return ok and r == true
end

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
      local p1 = modDir .. "\\Network\\overlay.py"
      if fileExists(p1) then return p1 end
      local p2 = modDir .. "\\..\\HogwartsP2PCoop\\Network\\overlay.py"
      if fileExists(p2) then return p2 end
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
    ipc.log("P2P Bridge: Network\\overlay.py not found (check overlay_path.txt)")
    return false
  end
  local pyw = getPythonwExe()
  local flags = hidden and "--hidden --watch-game" or "--watch-game"
  local cmd = 'start "" ' .. pyw .. ' "' .. scriptPath .. '" ' .. flags
  ipc.log("P2P Bridge: launching F8 Tailscale overlay: " .. cmd)
  pcall(os.execute, cmd)
  return true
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

local function lerpAngle(a, b, t)
  local diff = ((b - a + 180) % 360) - 180
  return a + diff * t
end

local function jesc(s)
  return tostring(s or ""):gsub("\\", "\\\\"):gsub('"', '\\"')
end

local function writeModStatus(state)
  local guest = api and api.getGuestPawn and api.getGuestPawn() or nil
  local guestReady = valid(guest)
  local peerJson = {}
  if activePeerPid ~= nil then
    peerJson[#peerJson + 1] = string.format(
      '{"pid":%d,"name":"%s","is_ghost":%s,"ghost_mode":"%s","ready":%s,"head_valid":%s,'
        .. '"pieces_shown":1,"pieces_total":1,"playing":"biped_real","casts_played":%d,"lumos":0,"pos":[%.1f,%.1f,%.1f]}',
      activePeerPid, jesc(activePeerName or ("Wizard" .. activePeerPid)),
      tostring(activePeerGhost), jesc(activePeerGMode),
      tostring(guestReady), tostring(guestReady), castsPlayed,
      activePeerPos and activePeerPos.X or 0,
      activePeerPos and activePeerPos.Y or 0,
      activePeerPos and activePeerPos.Z or 0
    )
  end
  local json = string.format(
    '{"mod_version":"1.0-splitscreen-p2p","in_world":%s,"level":"%s","local_pos":[%.1f,%.1f,%.1f],'
      .. '"look_ready":true,"casts_sent":%d,"dmg_applied":%d,"enemy_ok":%d,'
      .. '"daemon_role":"%s","daemon_ghost":%d,"ghost_mode":"%s","combat":%d,'
      .. '"peers":[%s],"timestamp":%d}\n',
    tostring(inWorldReported), jesc(state and state.level or ""),
    state and state.x or 0, state and state.y or 0, state and state.z or 0,
    sync.castsSent, sync.dmgApplied,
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

-- Play an exact UAnimMontage on the real Biped_Player without breaking its AnimBlueprint!
local function playGuestMontage(guestPawn, montagePath, startPos, playRate)
  if not (valid(guestPawn) and montagePath and montagePath ~= "") then return false end
  local mtg = spellAssets.loadAsset(montagePath)
  if not valid(mtg) then return false end
  local rate = (tonumber(playRate) and tonumber(playRate) > 0.05) and tonumber(playRate) or 1.0
  local pos  = math.max(0.0, tonumber(startPos) or 0.0)
  local played = false

  pcall(function()
    local mesh = guestPawn.Mesh
    if valid(mesh) and mesh.GetAnimInstance then
      local ai = mesh:GetAnimInstance()
      if valid(ai) and ai.Montage_Play then
        ai:Montage_Play(mtg, rate, 0, pos, true)
        played = true
      end
    end
  end)
  if not played then
    pcall(function()
      if guestPawn.PlayAnimMontage then
        guestPawn:PlayAnimMontage(mtg, rate, FName("None"))
        played = true
      end
    end)
  end
  if played then
    activeMontagePath = montagePath
    activeMontageObj  = mtg
    activeMontagePos  = pos
  end
  return played
end

-- Sync continuous montage state (start, restart, play rate, drift correction, stop)
local function syncGuestMontage(guestPawn, montagePath, remotePos, remoteRate)
  if not valid(guestPawn) then return end
  local mpath = tostring(montagePath or "")
  local rpos  = math.max(0.0, tonumber(remotePos) or 0.0)
  local rrate = (tonumber(remoteRate) and tonumber(remoteRate) > 0.05) and tonumber(remoteRate) or 1.0

  if mpath == "" then
    if activeMontagePath ~= "" and valid(activeMontageObj) then
      pcall(function()
        local mesh = guestPawn.Mesh
        if valid(mesh) and mesh.GetAnimInstance then
          local ai = mesh:GetAnimInstance()
          if valid(ai) and ai.Montage_Stop then
            ai:Montage_Stop(0.15, activeMontageObj)
          end
        end
      end)
    end
    activeMontagePath = ""
    activeMontageObj  = nil
    activeMontagePos  = 0.0
    return
  end

  local restarted = (mpath == activeMontagePath) and (rpos + 0.25 < activeMontagePos)
  if mpath ~= activeMontagePath or restarted or not valid(activeMontageObj) then
    playGuestMontage(guestPawn, mpath, rpos, rrate)
    return
  end

  -- Keep play rate & playback position tightly synced without snapping
  pcall(function()
    local mesh = guestPawn.Mesh
    if valid(mesh) and mesh.GetAnimInstance then
      local ai = mesh:GetAnimInstance()
      if valid(ai) then
        if ai.Montage_SetPlayRate then ai:Montage_SetPlayRate(activeMontageObj, rrate) end
        if ai.Montage_GetPosition and ai.Montage_SetPosition then
          local curPos = tonumber(ai:Montage_GetPosition(activeMontageObj)) or rpos
          if math.abs(curPos - rpos) > 0.25 then
            ai:Montage_SetPosition(activeMontageObj, rpos)
          end
        end
      end
    end
  end)
  activeMontagePos = rpos
end

-- Fallback spell-cast animation when a cast arrives without an explicit UAnimMontage
local function playGuestCastFallback(guestPawn, kind)
  if not valid(guestPawn) then return end
  local k = (kind == "utility") and "light" or (kind or "light")
  local list = (app.CAST_CLIPS and app.CAST_CLIPS[k]) or (app.CAST_CLIPS and app.CAST_CLIPS.light)
  if not (list and #list > 0) then return end
  castClipIndex = (castClipIndex % #list) + 1
  local clip = spellAssets.loadAsset(list[castClipIndex])
  if not valid(clip) then return end
  pcall(function()
    local mesh = guestPawn.Mesh
    if valid(mesh) and mesh.GetAnimInstance then
      local ai = mesh:GetAnimInstance()
      if valid(ai) and ai.PlaySlotAnimationAsDynamicMontage then
        ai:PlaySlotAnimationAsDynamicMontage(clip, FName("UpperBody"), 0.12, 0.18, 1.0, 1, -1.0, 0.0)
      end
    end
  end)
end

-- Drive HLSplitProbe's real 2nd Biped_Player pawn to match the remote Tailscale peer
local function driveGuestPawn(world, guestPawn, guestPc, pdata, castsMap)
  if not (valid(guestPawn) and pdata) then return end

  -- 1. Smoothly move the real Biped_Player pawn (teleport on big jumps > 1500 cm)
  --    Note: coop_sync exports Mesh Z (feet), while Biped_Player actor origin is capsule center (+88 cm)
  local targetX = (pdata.x or 0) + (tonumber(pdata.vx) or 0) * 0.016
  local targetY = (pdata.y or 0) + (tonumber(pdata.vy) or 0) * 0.016
  local targetZ = (pdata.z or 0) + 88.0 + (tonumber(pdata.vz) or 0) * 0.012
  local targetYaw = ((pdata.yaw or 0) + 90.0) % 360.0

  local curLoc = nil
  pcall(function() curLoc = guestPawn:K2_GetActorLocation() end)
  local cur = activePeerPos or (curLoc and { X = curLoc.X, Y = curLoc.Y, Z = curLoc.Z }) or { X = targetX, Y = targetY, Z = targetZ }
  local dx, dy, dz = targetX - cur.X, targetY - cur.Y, targetZ - cur.Z
  local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
  local isBigJump = dist > 1500.0
  local alphaXY = isBigJump and 1.0 or 0.52
  local alphaZ  = isBigJump and 1.0 or 0.45

  local nextPos = {
    X = cur.X + dx * alphaXY,
    Y = cur.Y + dy * alphaXY,
    Z = cur.Z + dz * alphaZ,
  }
  activePeerPos = nextPos
  activePeerYaw = isBigJump and targetYaw or lerpAngle(activePeerYaw or targetYaw, targetYaw, 0.48)

  local nextRot = { Pitch = 0.0, Yaw = activePeerYaw, Roll = 0.0 }
  pcall(function()
    if isBigJump then
      guestPawn:K2_SetActorLocationAndRotation(nextPos, nextRot, false, {}, true)
      for _, f in ipairs({ "MaxAirHeight", "LastGroundHeight", "JumpStartHeight" }) do
        pcall(function() guestPawn[f] = nextPos.Z end)
      end
    else
      guestPawn:K2_SetActorLocationAndRotation(nextPos, nextRot, false, {}, false)
    end
  end)

  -- 2. Feed true 3D velocity, crouch, movement mode & control rotation so native AnimBP matches 1:1!
  pcall(function()
    local cm = guestPawn.CharacterMovement
    if valid(cm) then
      local vx = tonumber(pdata.vx) or 0.0
      local vy = tonumber(pdata.vy) or 0.0
      local sp = tonumber(pdata.speed) or 0.0
      local vz = tonumber(pdata.vz) or 0.0
      if math.abs(vx) < 0.5 and math.abs(vy) < 0.5 and sp > 5.0 then
        local yawRad = math.rad(activePeerYaw)
        vx = math.cos(yawRad) * sp
        vy = math.sin(yawRad) * sp
      end
      cm.Velocity = { X = vx, Y = vy, Z = vz }
      if pdata.flying == 1 or pdata.mode == 5 then
        if cm.SetMovementMode then cm:SetMovementMode(5, 0) end -- MOVE_Flying
      elseif pdata.mode == 3 or math.abs(vz) > 120.0 then
        if cm.SetMovementMode then cm:SetMovementMode(3, 0) end -- MOVE_Falling
      else
        if cm.SetMovementMode then cm:SetMovementMode(1, 0) end -- MOVE_Walking
      end
    end
  end)

  -- Sync crouch / stealth stance
  local wantCrouch = (tonumber(pdata.crouching) or 0) == 1 and 1 or 0
  if wantCrouch ~= activeGuestCrouch then
    activeGuestCrouch = wantCrouch
    pcall(function()
      if wantCrouch == 1 and guestPawn.Crouch then
        guestPawn:Crouch(false)
      elseif wantCrouch == 0 and guestPawn.UnCrouch then
        guestPawn:UnCrouch(false)
      end
    end)
  end

  pcall(function()
    if valid(guestPc) and guestPc.SetControlRotation then
      guestPc:SetControlRotation({ Pitch = pdata.pitch or 0.0, Yaw = activePeerYaw, Roll = 0.0 })
    end
  end)

  -- 3. Sync exact active UAnimMontage (spell casts, dodges, potions, emotes, broom mount, hit reactions!)
  syncGuestMontage(guestPawn, pdata.anim_montage, pdata.anim_pos, pdata.anim_rate)

  -- 4. Sync "Play as" NPC preset & Display Name if changed
  local remoteFace = (pdata.play_as and pdata.play_as ~= "" and pdata.play_as ~= "none") and pdata.play_as or nil
  if remoteFace ~= activePeerFace then
    activePeerFace = remoteFace
    if api and api.setGuestFace then
      pcall(api.setGuestFace, remoteFace)
    end
  end
  if pdata.name and pdata.name ~= "" and pdata.name ~= activePeerName then
    activePeerName = pdata.name
    if api and api.setGuestName then
      local first, last = pdata.name:match("^(%S+)%s*(.*)$")
      pcall(api.setGuestName, first or pdata.name, last or "")
    end
  end

  -- 5. Replicate remote peer's Niagara/Cascade spell casts + exact cast montage on HL_HER()!
  local castEv = castsMap and castsMap[pdata.pid] or nil
  if castEv and castEv.seq and castEv.seq ~= lastCastSeq then
    lastCastSeq = castEv.seq
    castProxyRec.pid = pdata.pid
    castProxyRec.pos = { X = nextPos.X, Y = nextPos.Y, Z = nextPos.Z - 88.0 }
    castProxyRec.yaw = pdata.yaw or 0.0
    local mesh = nil
    pcall(function() mesh = guestPawn.Mesh end)
    castProxyRec.head = valid(mesh) and {
      IsValid = function() return valid(mesh) end,
      SkeletalMeshComponent = mesh,
    } or nil
    local okCast = spellRep.handleReplicatedCast(world, castProxyRec, castEv)
    if okCast then
      castsPlayed = castsPlayed + 1
      -- Play exact spell-casting montage if captured, else UpperBody dynamic montage fallback
      if castEv.anim_montage and castEv.anim_montage ~= "" then
        playGuestMontage(guestPawn, castEv.anim_montage, 0.0, 1.0)
      elseif activeMontagePath == "" then
        playGuestCastFallback(guestPawn, castEv.kind)
      end
    end
  end
end

local function teleportToPeer(source)
  if not (api and api.getHostPawn) then return end
  local pawn = api.getHostPawn()
  if not valid(pawn) then return end
  if activePeerGhost or not activePeerPos then
    ipc.sendCommand("summon_ghost")
    ipc.log(tostring(source or "TP") .. ": requested summon_ghost")
  else
    local target = { X = activePeerPos.X + 150.0, Y = activePeerPos.Y, Z = activePeerPos.Z + 60.0 }
    pcall(function() pawn:K2_TeleportTo(target, pawn:K2_GetActorRotation()) end)
    ipc.log(tostring(source or "TP") .. ": teleported to Tailscale peer " .. tostring(activePeerName))
  end
end

local function registerP2PHotkeys()
  local bindFn = HL_ORIG_REGISTER_KEYBIND or RegisterKeyBind
  if type(bindFn) ~= "function" or not Key then return end
  pcall(function()
    bindFn(Key.F5, function()
      ExecuteInGameThread(function() teleportToPeer("F5") end)
    end)
    bindFn(Key.F6, function()
      ExecuteInGameThread(function() ipc.sendCommand("toggle_ghost") end)
    end)
    bindFn(Key.F7, function()
      ExecuteInGameThread(function() ipc.sendCommand("cycle_ghost_mode") end)
    end)
    bindFn(Key.F8, function()
      ExecuteInGameThread(function()
        if ipc.isOverlayAlive() then
          ipc.sendOverlayToggle("toggle")
        else
          launchOverlayProcess(false)
        end
      end)
    end)
    bindFn(Key.F9, function()
      ExecuteInGameThread(function()
        ipc.log(string.format(
          "F9 P2P STATUS: in_world=%s daemon=%s ghost=%s joined=%s peer=%s casts_sent=%d casts_played=%d dmg_applied=%d",
          tostring(inWorldReported),
          tostring(lastMeta and lastMeta.role or "offline"),
          tostring(lastMeta and lastMeta.ghost_mode or "off"),
          tostring(api and api.isJoined and api.isJoined() or false),
          tostring(activePeerName or "none"),
          sync.castsSent, castsPlayed, sync.dmgApplied
        ))
      end)
    end)
    bindFn(Key.F10, function()
      ExecuteInGameThread(function() ipc.sendCommand("toggle_combat") end)
    end)
    bindFn(Key.F11, function()
      ExecuteInGameThread(function() ipc.sendCommand("revive_party") end)
    end)
    ipc.log("P2P Bridge hotkeys bound: F1=Split/Co-op Menu, F4=Antigravity, F5=TP/Summon, F6=Solo Ghost P2P, F7=Ghost Mode, F8=Tailscale P2P Overlay, F9=Status, F10=Ghost Combat, F11=Revive")
  end)
end

function M.start(bridgeApi)
  if started then return end
  started = true
  api = bridgeApi

  ipc.resetLog()
  ipc.log("HLSplitProbe Tailscale P2P Bridge v1.0 initializing...")

  -- Temporarily restore real RegisterKeyBind while antigrav registers F4
  local savedBind = RegisterKeyBind
  if HL_ORIG_REGISTER_KEYBIND then RegisterKeyBind = HL_ORIG_REGISTER_KEYBIND end
  pcall(antigrav.initHooks)
  registerP2PHotkeys()
  RegisterKeyBind = savedBind

  -- Auto-launch the F8 Tailscale P2P Overlay hidden in the background
  if not ipc.isOverlayAlive() then
    launchOverlayProcess(true)
  end

  LoopAsync(TICK_MS, function()
    if tickPending then return false end
    tickPending = true
    ExecuteInGameThread(function()
      local okTick, errTick = pcall(function()
        tickCount = tickCount + 1
        local pawn = api and api.getHostPawn and api.getHostPawn() or nil
        local pc = api and api.getHostPC and api.getHostPC() or nil
        local worldReady = isInWorld(pawn)

        if not worldReady then
          if inWorldReported then
            inWorldReported = false
            antigrav.clearAll()
            spellRep.clearAll()
            sync.writeLocalState({
              x = 0, y = 0, z = 0, pitch = 0, yaw = 0, roll = 0,
              speed = 0, vz = 0, mode = 0, flying = 0, lumos = 0, hp = 100, alive = 1,
              in_world = 0, level = "", quest = "", enemy_ok = 0, enemy_x = 0, enemy_y = 0, enemy_z = 0,
            })
            ipc.log("P2P Bridge: left playable world")
          end
          if tickCount % 30 == 0 then writeModStatus(nil) end
          return
        end

        local world = nil
        pcall(function() world = pawn:GetWorld() end)
        if not valid(world) then return end

        local worldAddr = nil
        pcall(function() worldAddr = world:GetAddress() end)
        if lastWorldAddr and worldAddr and lastWorldAddr ~= worldAddr then
          antigrav.clearAll()
          spellRep.clearAll()
        end
        lastWorldAddr = worldAddr

        if not inWorldReported then
          inWorldReported = true
          ipc.log("P2P Bridge: entered playable world! Level=" .. tostring(world:GetFName():ToString()))
        end

        -- 1. Export local player state (30 Hz) + current "Play as" selection
        local state = sync.readLocalState(pawn, os.clock(), pc)
        local myFace = (api and api.getGuestFace and api.getGuestFace()) or ""
        sync.writeLocalState(state)
        if myFace ~= "" and tickCount % 15 == 0 then
          ipc.writeAtomic("local.playas", "face=" .. tostring(myFace) .. "\n")
        end

        -- 2. Read remote Tailscale peers from p2p_daemon.py
        local meta, peerList = ipc.readPeersState()
        if meta then lastMeta = meta end
        local castsMap = ipc.readPeersCasts()

        spellRep.tick(world)
        antigrav.tick(0.033, world, pawn)

        -- Pick the first active remote peer in-world
        local primaryPeer = nil
        if peerList then
          for _, pdata in ipairs(peerList) do
            if pdata.in_world == 1 then
              primaryPeer = pdata
              break
            end
          end
        end

        if primaryPeer then
          peerMissTicks = 0
          activePeerPid = primaryPeer.pid
          activePeerName = primaryPeer.name
          activePeerGhost = primaryPeer.is_ghost == true
          activePeerGMode = primaryPeer.ghost_mode or ""

          local joined = api and api.isJoined and api.isJoined() or false
          local busy   = api and api.isBusy and api.isBusy() or false
          if not joined and not busy and (os.clock() - lastJoinAttempt) >= JOIN_COOLDOWN_S then
            lastJoinAttempt = os.clock()
            ipc.log("P2P Bridge: peer '" .. tostring(primaryPeer.name) .. "' (ghost=" .. tostring(activePeerGhost) .. ") in world -> joining real Biped_Player (Full-Screen P2P Mode)")
            if api and api.joinP2P then
              pcall(api.joinP2P)
            end
          elseif joined then
            local guestPawn = api.getGuestPawn and api.getGuestPawn() or nil
            local guestPc   = api.getGuestPC and api.getGuestPC() or nil
            driveGuestPawn(world, guestPawn, guestPc, primaryPeer, castsMap)
          end
        elseif peerList ~= nil then
          -- Only count misses when we got a valid peers.state read (not transient file lock)
          if HL_P2P and HL_P2P.active then
            peerMissTicks = peerMissTicks + 1
            if peerMissTicks >= MISS_LIMIT then
              peerMissTicks = 0
              activePeerPid = nil
              activePeerName = nil
              activePeerPos = nil
              activePeerFace = nil
              activePeerGhost = false
              activePeerGMode = ""
              activeGuestCrouch = 0
              activeMontagePath = ""
              activeMontageObj = nil
              activeMontagePos = 0.0
              if api and api.isJoined and api.isJoined() and not (api.isBusy and api.isBusy()) then
                ipc.log("P2P Bridge: remote peer disconnected -> cleanly leaving P2P guest")
                pcall(api.leaveP2P)
              end
            end
          end
        end

        -- 3. Co-op damage, enemy world sync, quest/clock sync, enemy aggro & revive (~6 Hz)
        if tickCount % 5 == 0 then
          local nowClk = os.clock()
          local role = lastMeta and lastMeta.role or "offline"
          local dmgMap = ipc.readPeersDmg()
          if dmgMap then sync.processIncomingDamage(pawn, dmgMap) end
          local revMap = ipc.readPeersRevive()
          if revMap then sync.processIncomingRevive(pawn, revMap) end
          if role == "host" then
            sync.exportNearbyEnemies(pawn, nowClk)
          elseif role == "join" then
            local enList = ipc.readPeersEnemies()
            if enList then sync.applyIncomingEnemies(pawn, enList) end
            sync.syncWorldAndQuestFromPeers(peerList, role, nowClk)
          end
          local gPawn = api and api.getGuestPawn and api.getGuestPawn() or nil
          if valid(gPawn) then
            sync.syncEnemyAggro(pawn, { gPawn }, nowClk)
          end
          local oseq, oact = ipc.readOverlayCommand()
          if oseq and oseq ~= lastOverlaySeq then
            lastOverlaySeq = oseq
            if oact == "teleport_peer" then
              teleportToPeer("Overlay")
            end
          end
        end

        -- 4. Slow periodic tasks (~1 Hz)
        if tickCount % 30 == 0 then
          pcall(sync.ensureWandHooks, pawn)
          writeModStatus(state)
        end
      end)
      if not okTick and tostring(errTick) ~= lastTickErr then
        lastTickErr = tostring(errTick)
        ipc.log("P2P Bridge TICK ERROR: " .. lastTickErr)
      end
      tickPending = false
    end)
    return false
  end)

  ipc.log("HLSplitProbe Tailscale P2P Bridge v1.0 active (30 Hz)")
end

return M
