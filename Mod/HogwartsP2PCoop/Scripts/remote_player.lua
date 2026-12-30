-- remote_player.lua (v0.2): Zero-flicker remote peer avatars with 3-second
-- disconnect grace period, Lumos wand PointLight, Protego shield glow, and
-- flying magical spell bolt projectiles!
local ipc = require("ipc")
local app = require("appearance")

local M = {}

local function valid(o) return o ~= nil and o:IsValid() end
local SMA_PATH = "/Script/Engine.SkeletalMeshActor"
local PL_PATH  = "/Script/Engine.PointLight"
local TICK_DT  = 0.0333 -- ~30 Hz (safe, smooth, zero UE4SS queue overflow)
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
  if not p or p == "" then return nil end
  local o = assetCache[p]
  if o and valid(o) then return o end
  o = nil
  pcall(function() o = StaticFindObject(p) end)
  if valid(o) then assetCache[p] = o; return o end
  -- Load unloaded face, hair, clothing, and texture assets from disk so remote players look exact!
  if LoadAsset then
    pcall(function() o = LoadAsset(p) end)
    if valid(o) then assetCache[p] = o; return o end
  end
  assetCache[p] = nil
  return nil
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
local function findFallbackClips()
  if fallbackClips then return fallbackClips end
  fallbackClips = {}
  local best = { idle = -1, walk = -1, run = -1 }
  for _, a in ipairs(FindAllOf("AnimSequence") or {}) do
    pcall(function()
      local l = a:GetFName():ToString():lower()
      if not (l:find("stu", 1, true) or l:find("biped", 1, true) or l:find("loco", 1, true)) then return end
      for _, bad in ipairs({ "cine", "intro", "study", "conv", "_to_", "turn", "start", "stop", "book", "carry", "yawn", "lean", "add" }) do
        if l:find(bad, 1, true) then return end
      end
      local kind = l:find("idle", 1, true) and "idle"
        or (l:find("fwd", 1, true) and (l:find("walk", 1, true) and "walk" or l:find("run", 1, true) and "run"))
        or nil
      if not kind then return end
      local sc = 1 + (l:find("stand", 1, true) and 3 or 0) + (l:find("stum", 1, true) and 2 or 0) + (l:find("loop", 1, true) and 1 or 0)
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

-- ===== Visual Spell Lights, Trails & Burst Effects (100% PointLight-only, crash-proof!) =====
local activeBolts = {} -- { light, tail, x, y, z, px, py, pz, vx, vy, vz, ticks, r, g, b, burst, radius }
local activeFlashes = {} -- { light, ticks, maxTicks, intensity, radius }
local MAX_ACTIVE_BOLTS = 8

local function spellProfileFor(kind, spell)
  local l = tostring(spell or ""):lower()
  if l:find("avada", 1, true) then
    return { r = 0.05, g = 1.0, b = 0.22, intensity = 420000, radius = 720, speed = 3200, ticks = 22, burst = 520000, aoe = false }
  elseif l:find("crucio", 1, true) or l:find("imperio", 1, true) then
    return { r = 0.14, g = 0.96, b = 0.30, intensity = 340000, radius = 640, speed = 2800, ticks = 20, burst = 400000, aoe = false }
  elseif l:find("incendio", 1, true) then
    return { r = 1.0, g = 0.24, b = 0.03, intensity = 400000, radius = 760, speed = 900, ticks = 10, burst = 480000, aoe = true }
  elseif l:find("confringo", 1, true) or l:find("bombarda", 1, true) then
    return { r = 1.0, g = 0.26, b = 0.04, intensity = 360000, radius = 680, speed = 2400, ticks = 22, burst = 480000, aoe = false }
  elseif l:find("diffindo", 1, true) or l:find("expelliarmus", 1, true) then
    return { r = 1.0, g = 0.08, b = 0.14, intensity = 300000, radius = 620, speed = 2900, ticks = 20, burst = 380000, aoe = false }
  elseif l:find("glacius", 1, true) or l:find("arresto", 1, true) then
    return { r = 0.18, g = 0.88, b = 1.0, intensity = 280000, radius = 620, speed = 2600, ticks = 20, burst = 360000, aoe = false }
  elseif l:find("levioso", 1, true) or l:find("transform", 1, true) then
    return { r = 1.0, g = 0.86, b = 0.12, intensity = 280000, radius = 620, speed = 2500, ticks = 20, burst = 360000, aoe = false }
  elseif l:find("accio", 1, true) or l:find("flipendo", 1, true) or l:find("depulso", 1, true) or l:find("descendo", 1, true) then
    return { r = 0.74, g = 0.22, b = 1.0, intensity = 300000, radius = 620, speed = 2600, ticks = 20, burst = 380000, aoe = false }
  elseif kind == "heavy" then
    return { r = 1.0, g = 0.24, b = 0.06, intensity = 280000, radius = 600, speed = 2400, ticks = 21, burst = 360000, aoe = false }
  end
  return { r = 1.0, g = 0.58, b = 0.18, intensity = 170000, radius = 480, speed = 2800, ticks = 19, burst = 220000, aoe = false }
end

local function spawnLightActor(world, loc, intensity, radius, r, g, b)
  local plClass = getPointLightClass()
  if not valid(plClass) then return nil end
  local a = nil
  pcall(function()
    a = world:SpawnActor(plClass, loc, { Pitch = 0, Yaw = 0, Roll = 0 })
    if valid(a) then
      pcall(function() a:SetActorEnableCollision(false) end)
      local rc = a.RootComponent
      if valid(rc) then pcall(function() rc:SetMobility(2) end) end -- Movable root required for runtime move/light!
      local lc = a.PointLightComponent or a.LightComponent
      if valid(lc) then
        pcall(function() lc:SetMobility(2) end) -- EComponentMobility::Movable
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

local function spawnFlash(world, loc, intensity, radius, r, g, b, ticks)
  if #activeFlashes >= 6 then
    local old = table.remove(activeFlashes, 1)
    pcall(function() if old and valid(old.light) then old.light:K2_DestroyActor() end end)
  end
  local light = spawnLightActor(world, loc, intensity, radius, r, g, b)
  if light then
    activeFlashes[#activeFlashes + 1] = { light = light, ticks = ticks, maxTicks = ticks, intensity = intensity, radius = radius }
  end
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

local function spawnSpellBolt(world, rec, kind, spell, tx, ty, tz)
  if not (valid(world) and rec and rec.pos) then return end
  local fwdRad = math.rad((rec.yaw or 0) + 90.0)
  local ox, oy, oz = getWandWorldPos(rec)
  local prof = spellProfileFor(kind, spell)

  -- Store spell color on peer for synchronized wand-tip muzzle glow
  rec.flashColor = { prof.r, prof.g, prof.b }

  if prof.aoe then
    -- Close-range AoE flame ring burst (e.g., Incendio)
    local bx = ox + math.cos(fwdRad) * 140.0
    local by = oy + math.sin(fwdRad) * 140.0
    spawnFlash(world, { X = bx, Y = by, Z = oz }, prof.burst, prof.radius + 120, prof.r, prof.g, prof.b, 12)
    return
  end

  local dx, dy, dz
  if tx and ty and (math.abs(tx) + math.abs(ty)) > 10.0 then
    dx, dy, dz = tx - ox, ty - oy, tz - oz
  else
    dx, dy, dz = math.cos(fwdRad), math.sin(fwdRad), 0.0
  end
  local len = math.sqrt(dx * dx + dy * dy + dz * dz)
  if len < 1.0 then dx, dy, dz, len = math.cos(fwdRad), math.sin(fwdRad), 0.0, 1.0 end
  local vx, vy, vz = (dx / len) * prof.speed, (dy / len) * prof.speed, (dz / len) * prof.speed

  if #activeBolts >= MAX_ACTIVE_BOLTS then
    local old = table.remove(activeBolts, 1)
    pcall(function() if old and valid(old.light) then old.light:K2_DestroyActor() end end)
    pcall(function() if old and valid(old.tail) then old.tail:K2_DestroyActor() end end)
  end

  local loc = { X = ox, Y = oy, Z = oz }
  local light = spawnLightActor(world, loc, prof.intensity, prof.radius, prof.r, prof.g, prof.b)
  local tail = spawnLightActor(world, loc, prof.intensity * 0.45, prof.radius * 0.75, prof.r, prof.g, prof.b)
  if light then
    activeBolts[#activeBolts + 1] = {
      light = light, tail = tail,
      x = ox, y = oy, z = oz, px = ox, py = oy, pz = oz,
      vx = vx, vy = vy, vz = vz,
      ticks = prof.ticks, r = prof.r, g = prof.g, b = prof.b,
      burst = prof.burst, radius = prof.radius,
    }
  end
end

local function stepBolts(world)
  for i = #activeBolts, 1, -1 do
    local b = activeBolts[i]
    b.ticks = b.ticks - 1
    if b.ticks <= 0 or not valid(b.light) then
      if valid(world) and b.burst and b.burst > 0 then
        spawnFlash(world, { X = b.x, Y = b.y, Z = b.z }, b.burst, b.radius + 90, b.r, b.g, b.b, 6)
      end
      pcall(function() if valid(b.light) then b.light:K2_DestroyActor() end end)
      pcall(function() if valid(b.tail) then b.tail:K2_DestroyActor() end end)
      table.remove(activeBolts, i)
    else
      b.px, b.py, b.pz = b.x, b.y, b.z
      b.x = b.x + b.vx * TICK_DT
      b.y = b.y + b.vy * TICK_DT
      b.z = b.z + b.vz * TICK_DT
      local rot = { Pitch = 0, Yaw = 0, Roll = 0 }
      setActorTransform(b.light, { X = b.x, Y = b.y, Z = b.z }, rot, false)
      if valid(b.tail) then
        setActorTransform(b.tail, { X = b.px, Y = b.py, Z = b.pz }, rot, false)
      end
    end
  end

  for i = #activeFlashes, 1, -1 do
    local f = activeFlashes[i]
    f.ticks = f.ticks - 1
    if f.ticks <= 0 or not valid(f.light) then
      pcall(function() if valid(f.light) then f.light:K2_DestroyActor() end end)
      table.remove(activeFlashes, i)
    else
      local ratio = f.ticks / math.max(1, f.maxTicks)
      pcall(function()
        local lc = f.light.PointLightComponent or f.light.LightComponent
        if valid(lc) then
          lc:SetIntensity(f.intensity * ratio)
        end
      end)
    end
  end
end

local function clearBolts()
  for _, b in ipairs(activeBolts) do
    pcall(function() if valid(b.light) then b.light:K2_DestroyActor() end end)
    pcall(function() if valid(b.tail) then b.tail:K2_DestroyActor() end end)
  end
  for _, f in ipairs(activeFlashes) do
    pcall(function() if valid(f.light) then f.light:K2_DestroyActor() end end)
  end
  activeBolts = {}
  activeFlashes = {}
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
  local p = (rec.look and rec.look["anim." .. kind]) or app.OWN_CLIPS[kind]
  local clip = nil
  if p then
    local o = loadAsset(p)
    local headSkel = nil
    pcall(function() headSkel = app.pathOf(rec.head.SkeletalMeshComponent.SkeletalMesh.Skeleton) end)
    if o and (not headSkel or skeletonOf(o) == headSkel) then clip = o end
  end
  if clip then
    rec.clipCache[kind] = clip
    rec.studentRun = false
    return clip
  end
  local fb = nil
  if kind ~= "fall" then
    local c = findFallbackClips()
    fb = c[kind] or (kind == "run" and c.walk) or c.idle
    rec.studentRun = (kind == "run" and not c.run)
  end
  rec.clipTried[kind] = { at = now, clip = fb }
  return fb
end

local function playAnim(rec, kind, rate)
  local clip = clipFor(rec, kind) or (kind == "fall" and clipFor(rec, "idle"))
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
  if kind == "run" and rec.studentRun then r = 1.8 end
  local qr = math.floor(r * 12.5 + 0.5) / 12.5
  if rec.rate ~= qr then
    pcall(function() m:SetPlayRate(qr) end)
    rec.rate = qr
  end
end

local function updateWandLight(world, rec)
  local wantLight = (rec.lumos == 1) or ((rec.protegoTicks or 0) > 0) or ((rec.flashTicks or 0) > 0) or ((rec.utilTicks or 0) > 0)
  if not wantLight then
    if valid(rec.wandLight) then
      pcall(function() rec.wandLight:K2_DestroyActor() end)
      rec.wandLight = nil
    end
    return
  end

  local lx, ly, lz = getWandWorldPos(rec)

  if not valid(rec.wandLight) then
    rec.wandLight = spawnLightActor(world, { X = lx, Y = ly, Z = lz }, 3800, 480, 0.88, 0.95, 1.0)
  end
  if valid(rec.wandLight) then
    setActorTransform(rec.wandLight, { X = lx, Y = ly, Z = lz }, { Pitch = 0, Yaw = 0, Roll = 0 }, false)
    pcall(function()
      local lc = rec.wandLight.PointLightComponent or rec.wandLight.LightComponent
      if valid(lc) then
        if (rec.protegoTicks or 0) > 0 then
          lc:SetIntensity(220000)
          lc:SetAttenuationRadius(620)
          lc:SetLightColor({ R = 0.15, G = 0.62, B = 1.0, A = 1.0 }, true)
        elseif (rec.utilTicks or 0) > 0 then
          lc:SetIntensity(140000)
          lc:SetAttenuationRadius(680)
          lc:SetLightColor({ R = 0.65, G = 0.88, B = 1.0, A = 1.0 }, true)
        elseif (rec.flashTicks or 0) > 0 then
          local fc = rec.flashColor or { 1.0, 0.55, 0.18 }
          lc:SetIntensity(180000)
          lc:SetAttenuationRadius(520)
          lc:SetLightColor({ R = fc[1], G = fc[2], B = fc[3], A = 1.0 }, true)
        else
          lc:SetIntensity(95000)
          lc:SetAttenuationRadius(760)
          lc:SetLightColor({ R = 0.92, G = 0.96, B = 1.0, A = 1.0 }, true)
        end
      end
    end)
  end
end

function M.playCast(world, pid, kind, spell, tx, ty, tz)
  local rec = peers[pid]
  if not (rec and valid(rec.head)) then return end
  if kind == "lumos" then
    return
  end

  if valid(rec.wand) then
    pcall(function() rec.wand:SetActorHiddenInGame(false) end)
  end

  -- 1. ALWAYS trigger spell VFX & lighting FIRST (never blocked by an unloaded animation clip!)
  rec.castsPlayed = (rec.castsPlayed or 0) + 1
  if kind == "utility" then
    rec.utilTicks = 18
    local lx, ly, lz = getWandWorldPos(rec)
    spawnFlash(world, { X = lx, Y = ly, Z = lz }, 160000, 720, 0.65, 0.88, 1.0, 12)
  elseif kind == "protego" then
    rec.protegoTicks = 24
    local lx, ly, lz = getWandWorldPos(rec)
    spawnFlash(world, { X = lx, Y = ly, Z = lz }, 240000, 620, 0.15, 0.62, 1.0, 16)
  else
    rec.flashTicks = 7
    spawnSpellBolt(world, rec, kind, spell, tx, ty, tz)
  end

  -- 2. Play matching cast animation (with fallback to light cast clip if heavy/protego clip isn't loaded yet)
  local clip = nil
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

  ipc.log("peer " .. tostring(pid) .. " (" .. tostring(rec.name) .. ") cast " .. tostring(kind) .. " [" .. tostring(spell) .. "]")
end

local function buildPeer(pid, pdata, world, fallbackLookText)
  local rec = peers[pid] or { pid = pid, extras = {} }
  peers[pid] = rec
  clearPeer(rec)

  local peerLookText = ipc.readPeerLook(pid)
  local usedFallback = (peerLookText == nil)
  local lookText = peerLookText or fallbackLookText
  local look = app.parseLook(lookText)
  local smaClass = getSmaClass()
  if not valid(smaClass) then return false end

  local headMesh = loadAsset(look["head.mesh"])
  if not headMesh and fallbackLookText then
    local fb = app.parseLook(fallbackLookText)
    headMesh = loadAsset(fb["head.mesh"])
    if headMesh then
      look = fb
      usedFallback = true
    end
  end
  if not headMesh then return false end

  local spawnLoc = { X = pdata.x, Y = pdata.y, Z = pdata.z }
  local spawnRot = { Pitch = pdata.pitch or 0, Yaw = pdata.yaw or 0, Roll = pdata.roll or 0 }

  local okHead, head = pcall(spawnPiece, world, smaClass, spawnLoc, spawnRot, headMesh, nil, look, "head.mat.", nil)
  if not (okHead and valid(head)) then
    ipc.log("peer " .. pid .. ": head spawn failed: " .. tostring(head))
    return false
  end

  rec.head = head
  rec.look = look
  rec.usedFallback = usedFallback
  rec.lookVer = usedFallback and 0 or (pdata.look_ver or 0)
  rec.name = pdata.name
  rec.is_ghost = pdata.is_ghost
  rec.pos = { X = spawnLoc.X, Y = spawnLoc.Y, Z = spawnLoc.Z }
  rec.yaw = spawnRot.Yaw
  rec.missTicks = 0
  rec.playing, rec.playingAt, rec.rate, rec.clipCache, rec.clipTried = nil, nil, nil, nil, nil

  local leader = head.SkeletalMeshComponent
  playAnim(rec, "idle")

  local n = tonumber(look.pieces or "0") or 0
  local spawned = 0
  for i = 1, n do
    local m = loadAsset(look["piece." .. i .. ".mesh"])
    if m then
      local okP, pieceActor = pcall(
        spawnPiece, world, smaClass, spawnLoc, spawnRot, m,
        look["piece." .. i .. ".socket"], look, "piece." .. i .. ".mat.", leader
      )
      if okP and valid(pieceActor) then
        rec.extras[#rec.extras + 1] = pieceActor
        spawned = spawned + 1
      end
    end
  end

local function findWandSocket(leader, preferred)
  if not valid(leader) then return nil end
  local function hasSocket(name)
    if not name or name == "" or name == "None" then return false end
    local ok = false
    pcall(function()
      if leader.DoesSocketExist and leader:DoesSocketExist(FName(name)) then ok = true end
    end)
    if ok then return true end
    pcall(function()
      if leader.GetBoneIndex and leader:GetBoneIndex(FName(name)) >= 0 then ok = true end
    end)
    return ok
  end
  if hasSocket(preferred) then return preferred end
  for _, cand in ipairs(WAND_SOCKET_CANDIDATES) do
    if hasSocket(cand) then return cand end
  end
  return nil
end

local function spawnWandPiece(world, smaClass, spawnLoc, spawnRot, wandMesh, look, leader)
  local a = world:SpawnActor(smaClass, spawnLoc, spawnRot)
  if not valid(a) then return nil, nil, false end
  pcall(function() a:SetActorEnableCollision(false) end)
  local c = a.SkeletalMeshComponent
  if not valid(c) then return nil, nil, false end
  c:SetSkeletalMesh(wandMesh, false)
  setMaterials(c, "wand.mat.", look)
  showComp(c)
  pcall(function() a:SetActorHiddenInGame(false) end)

  -- NEVER call SetMasterPoseComponent on a wand (different skeleton collapses it to invisible!)
  local sock = findWandSocket(leader, look["wand.socket"])
  if sock then
    pcall(function() c:K2_AttachToComponent(leader, FName(sock), 2, 2, 2, false) end)
    return a, sock, false
  end
  return a, nil, true
end

  local wandMesh = loadAsset(look["wand.mesh"])
  if wandMesh then
    local okW, w, sock, manual = pcall(spawnWandPiece, world, smaClass, spawnLoc, spawnRot, wandMesh, look, leader)
    if okW and valid(w) then
      rec.wand = w
      rec.wandSocket = sock
      rec.wandManual = manual == true
      ipc.log(string.format("peer %d wand attached: socket=%s manual=%s", pid, tostring(sock or "none"), tostring(rec.wandManual)))
    end
  end

  local shownCount = 0
  for _, a in ipairs(rec.extras) do
    if isShown(a) then shownCount = shownCount + 1 end
  end
  rec.piecesShown = shownCount
  rec.piecesTotal = n
  rec.ready = isShown(head) and (spawned > 0 or n == 0)
  ipc.log(string.format(
    "peer %d (%s%s): BUILT ready=%s fallback=%s head=%s pieces=%d/%d pos=(%.0f,%.0f,%.0f)",
    pid, tostring(rec.name), rec.is_ghost and ", GHOST" or "",
    tostring(rec.ready), tostring(rec.usedFallback == true), tostring(isShown(head)), shownCount, n, spawnLoc.X, spawnLoc.Y, spawnLoc.Z
  ))
  return rec.ready
end

local function lerpAngle(a, b, t)
  local diff = ((b - a + 180) % 360) - 180
  return a + diff * t
end

function M.syncTick(world, peerList, castsMap, fallbackLookText, now, camPos)
  if not valid(world) then return end
  stepBolts(world)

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
        or (pdata.look_ver > 0 and (rec.lookVer ~= pdata.look_ver or rec.usedFallback) and (now - (rec.lastBuildAt or 0) >= 1))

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

        local cur = rec.pos or { X = pdata.x, Y = pdata.y, Z = pdata.z }
        local dx, dy, dz = pdata.x - cur.X, pdata.y - cur.Y, pdata.z - cur.Z
        local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
        local isBigJump = dist > 1500
        local alpha = isBigJump and 1.0 or 0.38
        rec.pos = { X = cur.X + dx * alpha, Y = cur.Y + dy * alpha, Z = cur.Z + dz * alpha }
        rec.yaw = isBigJump and pdata.yaw or lerpAngle(rec.yaw or pdata.yaw, pdata.yaw, 0.42)
        setActorTransform(rec.head, rec.pos, { Pitch = pdata.pitch or 0, Yaw = rec.yaw, Roll = pdata.roll or 0 }, isBigJump)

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
          M.playCast(world, pdata.pid, c.kind, c.spell, c.tx, c.ty, c.tz)
        end

        -- Smooth velocity + hysteresis prevents choppy animation restarts!
        local rawSp = pdata.speed or 0
        rec.smoothSpeed = (rec.smoothSpeed or rawSp) * 0.65 + rawSp * 0.35
        local sp = rec.smoothSpeed
        local vz = pdata.vz or 0
        if (rec.castTicks or 0) > 0 then
          rec.castTicks = rec.castTicks - 1
          if rec.castTicks == 0 or (sp > 300 and rec.castTicks < 8) then
            rec.castTicks = 0
            rec.playing = nil
          end
        end
        if (rec.castTicks or 0) == 0 then
          local curAnim = rec.locoState or "idle"
          local nextAnim = curAnim
          if math.abs(vz) > 260 or pdata.flying == 1 then
            nextAnim = "fall"
          elseif curAnim == "idle" then
            if sp > 45 then nextAnim = (sp > 350) and "run" or "walk" end
          elseif curAnim == "walk" then
            if sp < 18 then nextAnim = "idle"
            elseif sp > 350 then nextAnim = "run" end
          elseif curAnim == "run" then
            if sp < 18 then nextAnim = "idle"
            elseif sp < 260 then nextAnim = "walk" end
          else
            if sp < 25 then nextAnim = "idle"
            elseif sp < 320 then nextAnim = "walk"
            else nextAnim = "run" end
          end
          rec.locoState = nextAnim
          if nextAnim == "fall" then
            playAnim(rec, "fall")
          elseif nextAnim == "idle" then
            playAnim(rec, "idle")
          elseif nextAnim == "walk" then
            playAnim(rec, "walk", math.max(0.7, math.min(1.45, sp / 170)))
          else
            playAnim(rec, "run", math.max(0.65, math.min(1.3, sp / 670)))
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
  clearBolts()
  for pid, rec in pairs(peers) do
    clearPeer(rec)
    peers[pid] = nil
  end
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
