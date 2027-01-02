-- remote_player.lua (v0.2): Zero-flicker remote peer avatars with 3-second
-- disconnect grace period, Lumos wand PointLight, Protego shield glow, and
-- flying magical spell bolt projectiles!
local ipc = require("ipc")
local app = require("appearance")
local appRep = require("appearance_replication")
local spellRep = require("spell_replication")

local M = {}

local function valid(o) return o ~= nil and o:IsValid() end
local SMA_PATH = "/Script/Engine.SkeletalMeshActor"
local PL_PATH  = "/Script/Engine.PointLight"
local TICK_DT  = 0.0333 -- ~30 Hz (safe, crash-free UE4SS cadence)
local MISS_LIMIT = 90   -- 90 ticks (~3 seconds) before despawning a missing peer

local assetCache = {}
local smaClassCache = nil
local plClassCache = nil

local WAND_SOCKET_CANDIDATES = {
  "RightHandAttach", "SKT_RightHand", "WandSocket", "Wand_Socket",
  "RightHandSocket", "Weapon_R", "RightHand", "hand_r", "Hand_R",
  "RightHandMiddle1", "b_RightHand", "R_Hand",
}

local function loadAsset(p)
  return appRep.loadAsset(p)
end

local function getSmaClass()
  if valid(smaClassCache) then return smaClassCache end
  smaClassCache = StaticFindObject(SMA_PATH)
  return smaClassCache
end

local function getPointLightClass()
  if valid(plClassCache) then return plClassCache end
  plClassCache = StaticFindObject(PL_PATH)
  return plClassCache
end

local function skeletonOf(o)
  local s = nil
  pcall(function() s = app.pathOf(o.Skeleton) end)
  return s
end

local fallbackClips = nil
local function findFallbackClips(headSkel)
  if fallbackClips then return fallbackClips end
  fallbackClips = {}
  local best = { idle = -1, walk = -1, jog = -1, run = -1, crouch_idle = -1, crouch_walk = -1, fly = -1, hit = -1, injured_idle = -1 }
  for _, a in ipairs(FindAllOf("AnimSequence") or {}) do
    pcall(function()
      if headSkel and skeletonOf(a) ~= headSkel then return end
      local l = a:GetFName():ToString():lower()
      if not (l:find("stu", 1, true) or l:find("biped", 1, true) or l:find("loco", 1, true) or l:find("hu_bm_", 1, true) or l:find("hu_cmbt_", 1, true) or l:find("broom", 1, true)) then return end
      for _, bad in ipairs({ "cine", "intro", "study", "conv", "_to_", "turn", "start", "stop", "book", "carry", "yawn", "lean", "add", "sit", "sleep" }) do
        if l:find(bad, 1, true) then return end
      end
      local kind = nil
      if l:find("broom", 1, true) and (l:find("fly", 1, true) or l:find("idle", 1, true) or l:find("hover", 1, true)) then
        kind = "fly"
      elseif l:find("hit", 1, true) and (l:find("react", 1, true) or l:find("stagger", 1, true) or l:find("flinch", 1, true) or l:find("cmbt", 1, true)) then
        kind = "hit"
      elseif (l:find("injur", 1, true) or l:find("wound", 1, true) or l:find("exhaust", 1, true)) and l:find("idle", 1, true) then
        kind = "injured_idle"
      elseif (l:find("crouch", 1, true) or l:find("stealth", 1, true)) and l:find("idle", 1, true) then
        kind = "crouch_idle"
      elseif (l:find("crouch", 1, true) or l:find("stealth", 1, true)) and (l:find("walk", 1, true) or l:find("fwd", 1, true)) then
        kind = "crouch_walk"
      elseif l:find("idle", 1, true) then
        kind = "idle"
      elseif l:find("fwd", 1, true) and l:find("jog", 1, true) then
        kind = "jog"
      elseif l:find("fwd", 1, true) and l:find("walk", 1, true) then
        kind = "walk"
      elseif l:find("fwd", 1, true) and (l:find("run", 1, true) or l:find("sprint", 1, true)) then
        kind = "run"
      end
      if not kind then return end
      local sc = 1 + (l:find("hu_bm_", 1, true) and 4 or 0) + (l:find("stand", 1, true) and 3 or 0) + (l:find("loop", 1, true) and 2 or 0)
      if sc > best[kind] then best[kind], fallbackClips[kind] = sc, a end
    end)
  end
  return fallbackClips
end

local function applyParams(comp, k, base, pre, look)
  local same = look[pre .. ".same"]
  if same then pre = pre:gsub("%d+$", same) end
  if not (look[pre .. ".v.1"] or look[pre .. ".s.1"] or look[pre .. ".t.1"]) then return false end
  local mid = nil
  pcall(function() mid = comp:CreateDynamicMaterialInstance(k, base, FName("None")) end)
  if not valid(mid) then return false end
  local function each(kind, f)
    for i = 1, 256 do
      local line = look[pre .. "." .. kind .. "." .. i]
      if not line then break end
      local n, v = line:match("^(.-)|(.*)$")
      if n and n ~= "" then f(n, v) end
    end
  end
  each("v", function(n, v)
    local r, g, b, a = v:match("^([^,]+),([^,]+),([^,]+),([^,]+)$")
    r, g, b, a = tonumber(r), tonumber(g), tonumber(b), tonumber(a)
    if r and g and b and a then
      pcall(function() mid:SetVectorParameterValue(FName(n), { R = r, G = g, B = b, A = a }) end)
    end
  end)
  each("s", function(n, v)
    v = tonumber(v)
    if v then pcall(function() mid:SetScalarParameterValue(FName(n), v) end) end
  end)
  each("t", function(n, p)
    local tex = loadAsset(p)
    if tex then pcall(function() mid:SetTextureParameterValue(FName(n), tex) end) end
  end)
  return true
end

local function setMaterials(comp, prefix, look)
  for k = 0, 15 do
    local id = look[prefix .. k]
    if id and not id:find(":", 1, true) and not id:find("MaterialInstanceDynamic", 1, true) then
      local m = loadAsset(id)
      if m then
        pcall(function() comp:SetMaterial(k, m) end)
        pcall(applyParams, comp, k, m, prefix .. k, look)
      end
    end
  end
end

local function showComp(comp)
  pcall(function() comp:SetVisibility(true, false) end)
  pcall(function() comp:SetHiddenInGame(false, false) end)
  pcall(function() comp.VisibilityBasedAnimTickOption = 0 end)
end

local function setActorTransform(actor, loc, rot, teleport)
  if teleport then
    local ok = false
    pcall(function() ok = actor:K2_TeleportTo(loc, rot) end)
    if ok then return end
  end
  -- Use bTeleport=false for smooth movement so cloth/robes/hair & skeleton anims NEVER snap/reset!
  local moved = false
  pcall(function()
    if actor.K2_SetActorLocationAndRotation then
      moved = actor:K2_SetActorLocationAndRotation(loc, rot, false, {}, false)
    end
  end)
  if not moved then
    pcall(function() actor:K2_SetActorLocation(loc, false, {}, false) end)
    pcall(function() actor:K2_SetActorRotation(rot, false) end)
  end
end

local function spawnPiece(world, smaClass, spawnLoc, spawnRot, mesh, socket, look, matPrefix, leader)
  local a = world:SpawnActor(smaClass, spawnLoc, spawnRot)
  if not valid(a) then error("SpawnActor failed") end
  pcall(function() a:SetActorEnableCollision(false) end)
  local c = a.SkeletalMeshComponent
  if not valid(c) then error("missing SkeletalMeshComponent") end
  c:SetSkeletalMesh(mesh, false)
  if leader then
    if socket and socket ~= "" and socket ~= "None" then
      c:K2_AttachToComponent(leader, FName(socket), 2, 2, 2, false)
    else
      c:K2_AttachToComponent(leader, FName("None"), 2, 2, 2, false)
      c:SetMasterPoseComponent(leader, true)
    end
  end
  setMaterials(c, matPrefix, look)
  showComp(c)
  pcall(function() a:SetActorHiddenInGame(false) end)
  return a
end

local function isShown(a)
  local ok = false
  pcall(function()
    local c = a.SkeletalMeshComponent
    ok = valid(c) and valid(c.SkeletalMesh) and c.bVisible == true and c.bHiddenInGame ~= true and a.bHidden ~= true
  end)
  return ok
end

-- ===== Subtle Wand-Tip Light Helper (Natural non-blinding intensities!) =====
local function spawnLightActor(world, loc, intensity, radius, r, g, b)
  local plClass = getPointLightClass()
  if not valid(plClass) then return nil end
  local a = nil
  pcall(function()
    a = world:SpawnActor(plClass, loc, { Pitch = 0, Yaw = 0, Roll = 0 })
    if valid(a) then
      pcall(function() a:SetActorEnableCollision(false) end)
      local rc = a.RootComponent
      if valid(rc) then pcall(function() rc:SetMobility(2) end) end
      local lc = a.PointLightComponent or a.LightComponent
      if valid(lc) then
        pcall(function() lc:SetMobility(2) end)
        pcall(function() lc:SetCastShadows(false) end)
        pcall(function() lc:SetIntensity(intensity) end)
        pcall(function() lc:SetAttenuationRadius(radius) end)
        pcall(function() lc:SetLightColor({ R = r, G = g, B = b, A = 1.0 }, true) end)
        pcall(function() lc:SetVisibility(true, true) end)
      end
    end
  end)
  return valid(a) and a or nil
end

local function getWandWorldPos(rec)
  if rec and valid(rec.head) and rec.wandSocket then
    local sloc = nil
    pcall(function() sloc = rec.head.SkeletalMeshComponent:GetSocketLocation(FName(rec.wandSocket)) end)
    if sloc and (math.abs(sloc.X) + math.abs(sloc.Y)) > 1.0 then
      return sloc.X, sloc.Y, sloc.Z
    end
  end
  local fwdRad = math.rad((rec.yaw or 0) + 90.0)
  return rec.pos.X + math.cos(fwdRad) * 65.0, rec.pos.Y + math.sin(fwdRad) * 65.0, rec.pos.Z + 125.0
end

local peers = {}
local castClipCache = {}

local function clearPeer(rec)
  if not rec then return end
  for _, a in ipairs(rec.extras or {}) do
    pcall(function() if valid(a) then a:K2_DestroyActor() end end)
  end
  pcall(function() if valid(rec.wand) then rec.wand:K2_DestroyActor() end end)
  pcall(function() if valid(rec.wandLight) then rec.wandLight:K2_DestroyActor() end end)
  pcall(function() if valid(rec.head) then rec.head:K2_DestroyActor() end end)
  rec.extras, rec.wand, rec.wandLight, rec.head, rec.ready = {}, nil, nil, nil, false
  rec.wandSocket, rec.wandManual = nil, false
end

local function clipFor(rec, kind)
  rec.clipCache = rec.clipCache or {}
  if rec.clipCache[kind] and valid(rec.clipCache[kind]) then return rec.clipCache[kind] end
  local now = os.time()
  rec.clipTried = rec.clipTried or {}
  if rec.clipTried[kind] and now - rec.clipTried[kind].at < 10 then
    return rec.clipTried[kind].clip
  end
  local headSkel = nil
  pcall(function() headSkel = app.pathOf(rec.head.SkeletalMeshComponent.SkeletalMesh.Skeleton) end)
  local p = (rec.look and rec.look["anim." .. kind]) or app.OWN_CLIPS[kind]
  local clip = nil
  if p then
    local o = loadAsset(p)
    if o and (not headSkel or skeletonOf(o) == headSkel) then clip = o end
  end
  if clip then
    rec.clipCache[kind] = clip
    rec.studentRun = false
    return clip
  end
  local fb = nil
  if kind ~= "fall" then
    local c = findFallbackClips(headSkel)
    fb = c[kind]
      or (kind == "jog" and (rec.clipCache.run or c.run or rec.clipCache.walk or c.walk))
      or (kind == "run" and (c.jog or c.walk))
      or (kind == "crouch_walk" and (rec.clipCache.walk or c.walk))
      or (kind == "crouch_idle" and (rec.clipCache.idle or c.idle))
      or (kind == "fly" and (rec.clipCache.idle or c.idle))
      or c.idle
    rec.studentRun = (kind == "run" and not c.run)
  end
  rec.clipTried[kind] = { at = now, clip = fb }
  return fb
end

local function playAnim(rec, kind, rate)
  local clip = clipFor(rec, kind) or (kind == "fall" and clipFor(rec, "idle")) or clipFor(rec, "idle")
  if not clip then return end
  local m = nil
  pcall(function() m = rec.head.SkeletalMeshComponent end)
  if not valid(m) then return end
  local at = nil
  pcall(function() at = clip:GetAddress() end)
  if rec.playing ~= kind or rec.playingAt ~= at then
    local ok = pcall(function()
      m:SetAnimationMode(1)
      m:PlayAnimation(clip, true)
    end)
    if not ok then return end
    rec.playing, rec.playingAt, rec.rate = kind, at, nil
  end
  local r = rate or 1.0
  if kind == "run" and rec.studentRun then r = 1.65 end
  if rec.rate == nil or math.abs(rec.rate - r) > 0.04 then
    pcall(function() m:SetPlayRate(r) end)
    rec.rate = r
  end
end

-- Lumos-only wand light (all residual legacy flash/protego/util orb lights removed!)
local function updateWandLight(world, rec)
  local wantLight = (rec.lumos == 1)
  if not wantLight then
    if valid(rec.wandLight) then
      pcall(function() rec.wandLight:K2_DestroyActor() end)
      rec.wandLight = nil
    end
    return
  end

  local lx, ly, lz = getWandWorldPos(rec)
  if not valid(rec.wandLight) then
    rec.wandLight = spawnLightActor(world, { X = lx, Y = ly, Z = lz }, 4200, 460, 0.90, 0.95, 1.0)
  end
  if valid(rec.wandLight) then
    setActorTransform(rec.wandLight, { X = lx, Y = ly, Z = lz }, { Pitch = 0, Yaw = 0, Roll = 0 }, false)
  end
end

function M.playCast(world, pid, ev)
  local rec = peers[pid]
  if not (rec and valid(rec.head) and ev) then return end

  local accepted = spellRep.handleReplicatedCast(world, rec, ev)
  if not accepted then return end

  local kind = ev.kind or "light"
  local spell = ev.spell or ""
  if kind == "lumos" then return end

  if valid(rec.wand) then
    pcall(function() rec.wand:SetActorHiddenInGame(false) end)
  end

  rec.castsPlayed = (rec.castsPlayed or 0) + 1

  -- Synchronized cast animation keyed to the exact same replicated event_id
  -- Prefer the exact UAnimMontage asset path sent by the caster when available!
  local clip = nil
  if ev.anim_montage and ev.anim_montage ~= "" then
    local mtg = castClipCache[ev.anim_montage]
    if not (mtg and valid(mtg)) then
      mtg = loadAsset(ev.anim_montage)
      castClipCache[ev.anim_montage] = mtg
    end
    if valid(mtg) then clip = mtg end
  end
  if not valid(clip) then
    local tryKinds = (kind == "utility") and { "light" } or { kind, "light" }
    for _, k in ipairs(tryKinds) do
      local list = {}
      for i = 1, 8 do
        local p = (rec.look and rec.look["cast." .. k .. "." .. i]) or (app.CAST_CLIPS[k] and app.CAST_CLIPS[k][i])
        if not p then break end
        list[#list + 1] = p
      end
      if #list > 0 then
        rec.castN = (rec.castN or 0) % #list + 1
        for offset = 0, #list - 1 do
          local idx = ((rec.castN + offset - 1) % #list) + 1
          local p = list[idx]
          local c = castClipCache[p]
          if not (c and valid(c)) then
            c = loadAsset(p)
            castClipCache[p] = c
          end
          if c and valid(c) then
            clip = c
            break
          end
        end
      end
      if clip then break end
    end
  end

  if clip then
    local len = 0.75
    pcall(function() len = clip.SequenceLength end)
    local rate = (kind == "utility") and 0.75 or 1.0
    local ok = pcall(function()
      local m = rec.head.SkeletalMeshComponent
      m:SetAnimationMode(1)
      m:PlayAnimation(clip, false)
      m:SetPlayRate(rate)
    end)
    if ok then
      rec.playing, rec.playingAt, rec.rate = "cast:" .. tostring(kind), nil, rate
      rec.castTicks = math.max(5, math.ceil((tonumber(len) or 0.75) / (TICK_DT * rate)))
    end
  end

  ipc.log("peer " .. tostring(pid) .. " (" .. tostring(rec.name) .. ") cast #" .. tostring(ev.seq) .. " " .. tostring(kind) .. " [" .. tostring(spell) .. "]")
end

local function buildPeer(pid, pdata, world, fallbackLookText)
  local rec = peers[pid] or { pid = pid, extras = {} }
  peers[pid] = rec
  clearPeer(rec)

  local ok = appRep.applyCharacterAppearance(rec, pid, pdata, world, fallbackLookText)
  if ok and valid(rec.head) then
    playAnim(rec, "idle")
  end
  return ok
end

local function lerpAngle(a, b, t)
  local diff = ((b - a + 180) % 360) - 180
  return a + diff * t
end

function M.syncTick(world, peerList, castsMap, fallbackLookText, now, camPos)
  if not valid(world) then return end
  spellRep.tick(world)

  -- If peerList is nil (transient file lock during Python os.replace), keep all peers untouched!
  if peerList == nil then return end

  local seen = {}
  for _, pdata in ipairs(peerList) do
    if pdata.in_world == 1 then
      seen[pdata.pid] = true
      local rec = peers[pdata.pid]
      if rec then rec.missTicks = 0 end

      local needsBuild = (not rec)
        or (not valid(rec.head))
        or (pdata.look_ver > 0 and rec.lookVer ~= pdata.look_ver and (now - (rec.lastBuildAt or 0) >= 2))

      if needsBuild and (now - (rec and rec.lastBuildAt or 0) >= 1) then
        if not rec then peers[pdata.pid] = { pid = pdata.pid, extras = {}, missTicks = 0 }; rec = peers[pdata.pid] end
        rec.lastBuildAt = now
        buildPeer(pdata.pid, pdata, world, fallbackLookText)
        rec = peers[pdata.pid]
      end

      if rec and valid(rec.head) then
        rec.name = pdata.name
        rec.is_ghost = pdata.is_ghost
        rec.rtt = pdata.rtt
        rec.quest = pdata.quest
        rec.ghost_mode = pdata.ghost_mode
        rec.lumos = pdata.lumos or 0
        rec.hp = pdata.hp or 100
        rec.maxHp = math.max(rec.maxHp or 100, rec.hp)

        -- Sync Ragdoll / Defeated state (safe physics ragdoll + clean upright recovery on revive!)
        local wantRagdoll = ((tonumber(pdata.ragdoll) or 0) == 1) or ((tonumber(pdata.alive) or 1) == 0)
        if wantRagdoll and not rec.ragdolled then
          rec.ragdolled = true
          pcall(function()
            local m = rec.head.SkeletalMeshComponent
            if valid(m) then
              if m.SetCollisionEnabled then m:SetCollisionEnabled(2) end -- PhysicsOnly
              if m.SetSimulatePhysics then m:SetSimulatePhysics(true) end
            end
          end)
        elseif not wantRagdoll and rec.ragdolled then
          rec.ragdolled = false
          pcall(function()
            local m = rec.head.SkeletalMeshComponent
            if valid(m) then
              if m.SetSimulatePhysics then m:SetSimulatePhysics(false) end
              if m.SetCollisionEnabled then m:SetCollisionEnabled(0) end
              m:SetAnimationMode(1)
            end
          end)
          rec.playing, rec.locoState = nil, nil
        end

        -- Sync Hit Reaction whenever peer takes damage (hit_seq increments)
        local rHit = tonumber(pdata.hit_seq) or 0
        if rHit > 0 and rHit ~= (rec.lastHitSeq or 0) then
          local hadPrev = (rec.lastHitSeq ~= nil)
          rec.lastHitSeq = rHit
          if hadPrev and not rec.ragdolled then
            local hitClip = clipFor(rec, "hit")
            if valid(hitClip) then
              pcall(function()
                local m = rec.head.SkeletalMeshComponent
                m:SetAnimationMode(1)
                m:PlayAnimation(hitClip, false)
                m:SetPlayRate(1.0)
              end)
              rec.playing, rec.playingAt, rec.castTicks = "hit", nil, 14
            end
          end
        end

        -- Velocity-predicted smooth interpolation for silky movement over both Solo Ghost & Tailscale P2P
        local predX = pdata.x + (tonumber(pdata.vx) or 0) * 0.016
        local predY = pdata.y + (tonumber(pdata.vy) or 0) * 0.016
        local predZ = pdata.z + (tonumber(pdata.vz) or 0) * 0.012
        local cur = rec.pos or { X = pdata.x, Y = pdata.y, Z = pdata.z }
        local dx, dy, dz = predX - cur.X, predY - cur.Y, predZ - cur.Z
        local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
        local isBigJump = dist > 1500
        local alphaXY = isBigJump and 1.0 or 0.52
        local alphaZ  = isBigJump and 1.0 or 0.45
        rec.pos = { X = cur.X + dx * alphaXY, Y = cur.Y + dy * alphaXY, Z = cur.Z + dz * alphaZ }
        rec.yaw = isBigJump and pdata.yaw or lerpAngle(rec.yaw or pdata.yaw, pdata.yaw, 0.48)
        if not rec.ragdolled then
          setActorTransform(rec.head, rec.pos, { Pitch = pdata.pitch or 0, Yaw = rec.yaw, Roll = pdata.roll or 0 }, isBigJump)
        end
        -- Keep skeletal animation ticking at full frame rate (never throttled!)
        pcall(function() rec.head.SkeletalMeshComponent.VisibilityBasedAnimTickOption = 0 end)

        -- Keep wand visible in hand (and update manual hand offset if no socket matched)
        if valid(rec.wand) then
          pcall(function() rec.wand:SetActorHiddenInGame(false) end)
          if rec.wandManual then
            local fwdRad = math.rad((rec.yaw or 0) + 90.0)
            local rightRad = math.rad(rec.yaw or 0)
            local wx = rec.pos.X + math.cos(fwdRad) * 34.0 + math.cos(rightRad) * 20.0
            local wy = rec.pos.Y + math.sin(fwdRad) * 34.0 + math.sin(rightRad) * 20.0
            local wz = rec.pos.Z + 112.0
            setActorTransform(rec.wand, { X = wx, Y = wy, Z = wz }, { Pitch = 0, Yaw = rec.yaw, Roll = 0 }, false)
          end
        end
        if (rec.protegoTicks or 0) > 0 then rec.protegoTicks = rec.protegoTicks - 1 end
        if (rec.utilTicks or 0) > 0 then rec.utilTicks = rec.utilTicks - 1 end
        if (rec.flashTicks or 0) > 0 then rec.flashTicks = rec.flashTicks - 1 end
        updateWandLight(world, rec)

        local c = castsMap and castsMap[pdata.pid]
        if c and c.seq and c.seq ~= (rec.lastCastSeq or 0) then
          rec.lastCastSeq = c.seq
          M.playCast(world, pdata.pid, c)
        end

        -- Sync exact active UAnimMontage on SkeletalMeshActor proxies (dodges, potions, spells, emotes)
        local rMtg = pdata.anim_montage or ""
        if rMtg ~= "" and rMtg ~= (rec.activeMontage or "") then
          local mtgObj = castClipCache[rMtg]
          if not (mtgObj and valid(mtgObj)) then
            mtgObj = loadAsset(rMtg)
            castClipCache[rMtg] = mtgObj
          end
          if valid(mtgObj) then
            local len = 0.85
            pcall(function() len = mtgObj.SequenceLength end)
            local rate = (tonumber(pdata.anim_rate) and tonumber(pdata.anim_rate) > 0.05) and tonumber(pdata.anim_rate) or 1.0
            local okM = pcall(function()
              local m = rec.head.SkeletalMeshComponent
              m:SetAnimationMode(1)
              m:PlayAnimation(mtgObj, false)
              m:SetPlayRate(rate)
            end)
            if okM then
              rec.activeMontage = rMtg
              rec.playing, rec.playingAt, rec.rate = "montage", nil, rate
              rec.castTicks = math.max(5, math.ceil((tonumber(len) or 0.85) / (TICK_DT * rate)))
            end
          end
        elseif rMtg == "" then
          rec.activeMontage = ""
        end

        -- Smooth velocity + vertical velocity filtering prevents stair/slope glitches and matches walk / jog / sprint / crouch / air / fly!
        local rawSp = pdata.speed or 0
        rec.smoothSpeed = (rec.smoothSpeed or rawSp) * 0.45 + rawSp * 0.55
        local sp = rec.smoothSpeed
        local rawVz = pdata.vz or 0
        rec.smoothVz = (rec.smoothVz or rawVz) * 0.50 + rawVz * 0.50
        local vz = rec.smoothVz
        if (rec.castTicks or 0) > 0 then
          rec.castTicks = rec.castTicks - 1
          if rec.castTicks == 0 or (sp > 360 and rec.castTicks < 6) then
            rec.castTicks = 0
            rec.playing = nil
            rec.locoState = nil
          end
        end
        if (rec.castTicks or 0) == 0 and not rec.ragdolled then
          local curAnim = rec.locoState or "idle"
          local nextAnim = curAnim
          local isCrouch = (tonumber(pdata.crouching) or 0) == 1
          local isInjured = (tonumber(pdata.injured) or 0) == 1
          local injMult = isInjured and 0.74 or 1.0
          if pdata.flying == 1 or pdata.mode == 5 then
            nextAnim = "fly"
          elseif pdata.mode == 3 or math.abs(vz) > 260 then
            nextAnim = "fall"
          elseif isCrouch then
            nextAnim = (sp > 22) and "crouch_walk" or "crouch_idle"
          elseif curAnim == "idle" or curAnim == "injured_idle" then
            if sp > 32 then
              nextAnim = (sp > 470) and "run" or ((sp > 240) and "jog" or "walk")
            else
              nextAnim = isInjured and "injured_idle" or "idle"
            end
          elseif curAnim == "walk" then
            if sp < 14 then nextAnim = isInjured and "injured_idle" or "idle"
            elseif sp > 470 then nextAnim = "run"
            elseif sp > 245 then nextAnim = "jog" end
          elseif curAnim == "jog" then
            if sp < 14 then nextAnim = isInjured and "injured_idle" or "idle"
            elseif sp < 185 then nextAnim = "walk"
            elseif sp > 470 then nextAnim = "run" end
          elseif curAnim == "run" then
            if sp < 14 then nextAnim = isInjured and "injured_idle" or "idle"
            elseif sp < 185 then nextAnim = "walk"
            elseif sp < 400 then nextAnim = "jog" end
          else
            if sp < 18 then nextAnim = isInjured and "injured_idle" or "idle"
            elseif sp < 230 then nextAnim = "walk"
            elseif sp < 450 then nextAnim = "jog"
            else nextAnim = "run" end
          end
          rec.locoState = nextAnim
          if nextAnim == "fly" then
            playAnim(rec, "fly", 1.0)
          elseif nextAnim == "fall" then
            playAnim(rec, "fall", 1.0)
          elseif nextAnim == "crouch_idle" then
            playAnim(rec, "crouch_idle", 1.0)
          elseif nextAnim == "crouch_walk" then
            playAnim(rec, "crouch_walk", math.max(0.70, math.min(1.35, (sp / 145) * injMult)))
          elseif nextAnim == "injured_idle" then
            playAnim(rec, "injured_idle", 0.9)
          elseif nextAnim == "idle" then
            playAnim(rec, "idle", 1.0)
          elseif nextAnim == "walk" then
            playAnim(rec, "walk", math.max(0.65, math.min(1.35, (sp / 165) * injMult)))
          elseif nextAnim == "jog" then
            playAnim(rec, "jog", math.max(0.70, math.min(1.25, (sp / 340) * injMult)))
          else
            playAnim(rec, "run", math.max(0.70, math.min(1.30, (sp / 600) * injMult)))
          end
        end
      end
    end
  end

  -- 3-second grace period before despawning missing peers (eliminates any transient flicker!)
  for pid, rec in pairs(peers) do
    if not seen[pid] then
      rec.missTicks = (rec.missTicks or 0) + 1
      if rec.missTicks >= MISS_LIMIT then
        clearPeer(rec)
        peers[pid] = nil
        ipc.log("peer " .. tostring(pid) .. ": removed after grace timeout")
      end
    end
  end
end

function M.clearAll()
  spellRep.clearAll()
  for pid, rec in pairs(peers) do
    clearPeer(rec)
    peers[pid] = nil
  end
end

function M.getPeerActors()
  local out = {}
  for _, rec in pairs(peers) do
    if rec and valid(rec.head) and not rec.ragdolled then
      out[#out + 1] = rec.head
    end
  end
  return out
end

function M.getFirstPeerPos()
  for _, rec in pairs(peers) do
    if rec and valid(rec.head) and rec.pos then
      return rec.pos, rec.name, rec.is_ghost
    end
  end
  return nil
end

function M.getSummary()
  local out = {}
  for pid, rec in pairs(peers) do
    out[#out + 1] = {
      pid = pid,
      name = rec.name or ("Wizard" .. pid),
      is_ghost = rec.is_ghost == true,
      ghost_mode = rec.ghost_mode or "",
      ready = rec.ready == true,
      head_valid = valid(rec.head),
      pieces_shown = rec.piecesShown or 0,
      pieces_total = rec.piecesTotal or 0,
      playing = rec.playing or "none",
      casts_played = rec.castsPlayed or 0,
      lumos = rec.lumos or 0,
      x = rec.pos and rec.pos.X or 0,
      y = rec.pos and rec.pos.Y or 0,
      z = rec.pos and rec.pos.Z or 0,
    }
  end
  return out
end

return M
