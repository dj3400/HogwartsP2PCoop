-- remote_player.lua (v0.2): Zero-flicker remote peer avatars with 3-second
-- disconnect grace period, Lumos wand PointLight, Protego shield glow, and
-- flying magical spell bolt projectiles!
local ipc = require("ipc")
local app = require("appearance")

local M = {}

local function valid(o) return o ~= nil and o:IsValid() end
local SMA_PATH = "/Script/Engine.SkeletalMeshActor"
local PL_PATH  = "/Script/Engine.PointLight"
local TICK_DT  = 0.05  -- 20 Hz
local MISS_LIMIT = 60  -- 60 ticks (3 seconds) before despawning a missing peer

local assetCache = {}
local smaClassCache = nil
local plClassCache = nil

local function loadAsset(p)
  if not p or p == "" then return nil end
  local o = assetCache[p]
  if o and valid(o) then return o end
  o = nil
  pcall(function() o = StaticFindObject(p) end)
  if valid(o) then assetCache[p] = o; return o end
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
    if id then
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

local function setActorTransform(actor, loc, rot)
  local ok = false
  pcall(function() ok = actor:K2_TeleportTo(loc, rot) end)
  if not ok then
    pcall(function() actor:K2_SetActorLocation(loc, false, {}, true) end)
    pcall(function() actor:K2_SetActorRotation(rot, true) end)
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

-- ===== Visual Spell Lights & Flying Spell Bolts =====
local activeBolts = {} -- { actor, x, y, z, vx, vy, vz, ticks }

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
        pcall(function() lc:SetIntensity(intensity) end)
        pcall(function() lc:SetAttenuationRadius(radius) end)
        pcall(function() lc:SetLightColor({ R = r, G = g, B = b, A = 1.0 }, true) end)
        pcall(function() lc:SetVisibility(true, true) end)
      end
    end
  end)
  return valid(a) and a or nil
end

local function spawnSpellBolt(world, rec, kind, tx, ty, tz)
  if not (valid(world) and rec and rec.pos) then return end
  -- Origin near wand/chest height slightly forward of peer
  local fwdRad = math.rad((rec.yaw or 0) + 90.0)
  local ox = rec.pos.X + math.cos(fwdRad) * 65.0
  local oy = rec.pos.Y + math.sin(fwdRad) * 65.0
  local oz = rec.pos.Z + 125.0

  local dx, dy, dz
  if tx and ty and (math.abs(tx) + math.abs(ty)) > 10.0 then
    dx, dy, dz = tx - ox, ty - oy, (tz + 90.0) - oz
  else
    dx, dy, dz = math.cos(fwdRad), math.sin(fwdRad), 0.0
  end
  local len = math.sqrt(dx * dx + dy * dy + dz * dz)
  if len < 1.0 then dx, dy, dz, len = math.cos(fwdRad), math.sin(fwdRad), 0.0, 1.0 end
  local speed = (kind == "heavy") and 2200.0 or 2600.0
  local vx, vy, vz = (dx / len) * speed, (dy / len) * speed, (dz / len) * speed

  -- Tight, punchy magical bolt: warm red-orange for heavy spells, crisp golden-spark for basic casts
  local r, g, b = 1.0, 0.72, 0.25
  if kind == "heavy" then r, g, b = 1.0, 0.22, 0.06 end
  local bolt = spawnLightActor(world, { X = ox, Y = oy, Z = oz }, (kind == "heavy") and 11000 or 6500, 240, r, g, b)
  if bolt then
    activeBolts[#activeBolts + 1] = { actor = bolt, x = ox, y = oy, z = oz, vx = vx, vy = vy, vz = vz, ticks = 10 }
  end
end

local function stepBolts()
  for i = #activeBolts, 1, -1 do
    local b = activeBolts[i]
    b.ticks = b.ticks - 1
    if b.ticks <= 0 or not valid(b.actor) then
      pcall(function() if valid(b.actor) then b.actor:K2_DestroyActor() end end)
      table.remove(activeBolts, i)
    else
      b.x = b.x + b.vx * TICK_DT
      b.y = b.y + b.vy * TICK_DT
      b.z = b.z + b.vz * TICK_DT
      setActorTransform(b.actor, { X = b.x, Y = b.y, Z = b.z }, { Pitch = 0, Yaw = 0, Roll = 0 })
    end
  end
end

local function clearBolts()
  for _, b in ipairs(activeBolts) do
    pcall(function() if valid(b.actor) then b.actor:K2_DestroyActor() end end)
  end
  activeBolts = {}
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
  if rec.rate ~= r then
    pcall(function() m:SetPlayRate(r) end)
    rec.rate = r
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

  local fwdRad = math.rad((rec.yaw or 0) + 90.0)
  local lx = rec.pos.X + math.cos(fwdRad) * 55.0
  local ly = rec.pos.Y + math.sin(fwdRad) * 55.0
  local lz = rec.pos.Z + 135.0

  if not valid(rec.wandLight) then
    rec.wandLight = spawnLightActor(world, { X = lx, Y = ly, Z = lz }, 3800, 480, 0.88, 0.95, 1.0)
  end
  if valid(rec.wandLight) then
    setActorTransform(rec.wandLight, { X = lx, Y = ly, Z = lz }, { Pitch = 0, Yaw = 0, Roll = 0 })
    pcall(function()
      local lc = rec.wandLight.PointLightComponent or rec.wandLight.LightComponent
      if valid(lc) then
        if (rec.protegoTicks or 0) > 0 then
          lc:SetIntensity(9000)
          lc:SetAttenuationRadius(360)
          lc:SetLightColor({ R = 0.2, G = 0.65, B = 1.0, A = 1.0 }, true)
        elseif (rec.utilTicks or 0) > 0 then
          lc:SetIntensity(4500)
          lc:SetAttenuationRadius(420)
          lc:SetLightColor({ R = 0.72, G = 0.88, B = 1.0, A = 1.0 }, true)
        elseif (rec.flashTicks or 0) > 0 then
          lc:SetIntensity(5200)
          lc:SetAttenuationRadius(260)
          lc:SetLightColor({ R = 1.0, G = 0.55, B = 0.18, A = 1.0 }, true)
        else
          lc:SetIntensity(3800)
          lc:SetAttenuationRadius(480)
          lc:SetLightColor({ R = 0.88, G = 0.95, B = 1.0, A = 1.0 }, true)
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
  if kind == "utility" then
    rec.utilTicks = 10
    if valid(rec.wand) then
      pcall(function() rec.wand:SetActorHiddenInGame(false) end)
      rec.wandTicks = math.ceil(5.0 / TICK_DT)
    end
    rec.castsPlayed = (rec.castsPlayed or 0) + 1
    ipc.log("peer " .. tostring(pid) .. " (" .. tostring(rec.name) .. ") utility [" .. tostring(spell) .. "]")
    return
  end
  local list = {}
  for i = 1, 8 do
    local p = (rec.look and rec.look["cast." .. kind .. "." .. i]) or (app.CAST_CLIPS[kind] and app.CAST_CLIPS[kind][i])
    if not p then break end
    list[#list + 1] = p
  end
  if #list == 0 then return end
  rec.castN = (rec.castN or 0) % #list + 1
  local p = list[rec.castN]
  local clip = castClipCache[p]
  if not (clip and valid(clip)) then
    clip = loadAsset(p)
    castClipCache[p] = clip
  end
  if not clip then return end
  local len = 0.85
  pcall(function() len = clip.SequenceLength end)
  local ok = pcall(function()
    local m = rec.head.SkeletalMeshComponent
    m:SetAnimationMode(1)
    m:PlayAnimation(clip, false)
    m:SetPlayRate(1.0)
  end)
  if ok then
    rec.playing, rec.playingAt, rec.rate = "cast:" .. kind, nil, 1.0
    rec.castTicks = math.max(3, math.ceil((tonumber(len) or 0.85) / TICK_DT))
    rec.castsPlayed = (rec.castsPlayed or 0) + 1
    if valid(rec.wand) then
      pcall(function() rec.wand:SetActorHiddenInGame(false) end)
      rec.wandTicks = math.ceil(8.0 / TICK_DT)
    end
    if kind == "protego" then
      rec.protegoTicks = 14
    else
      rec.flashTicks = 3
      spawnSpellBolt(world, rec, kind, tx, ty, tz)
    end
    ipc.log("peer " .. tostring(pid) .. " (" .. tostring(rec.name) .. ") cast " .. tostring(kind) .. " [" .. tostring(spell) .. "]")
  end
end

local function buildPeer(pid, pdata, world, fallbackLookText)
  local rec = peers[pid] or { pid = pid, extras = {} }
  peers[pid] = rec
  clearPeer(rec)

  local lookText = ipc.readPeerLook(pid) or fallbackLookText
  local look = app.parseLook(lookText)
  local smaClass = getSmaClass()
  if not valid(smaClass) then return false end

  local headMesh = loadAsset(look["head.mesh"])
  if not headMesh and fallbackLookText then
    local fb = app.parseLook(fallbackLookText)
    headMesh = loadAsset(fb["head.mesh"])
    if headMesh then look = fb end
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
  rec.lookVer = pdata.look_ver or 0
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

  local wandMesh = loadAsset(look["wand.mesh"])
  if wandMesh then
    local okW, w = pcall(
      spawnPiece, world, smaClass, spawnLoc, spawnRot, wandMesh,
      look["wand.socket"], look, "wand.mat.", leader
    )
    if okW and valid(w) then
      rec.wand = w
      pcall(function() w:SetActorHiddenInGame(true) end)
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
    "peer %d (%s%s): BUILT ready=%s head=%s pieces=%d/%d pos=(%.0f,%.0f,%.0f)",
    pid, tostring(rec.name), rec.is_ghost and ", GHOST" or "",
    tostring(rec.ready), tostring(isShown(head)), shownCount, n, spawnLoc.X, spawnLoc.Y, spawnLoc.Z
  ))
  return rec.ready
end

local function lerpAngle(a, b, t)
  local diff = ((b - a + 180) % 360) - 180
  return a + diff * t
end

function M.syncTick(world, peerList, castsMap, fallbackLookText, now)
  if not valid(world) then return end
  stepBolts()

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
        or (pdata.look_ver > 0 and rec.lookVer ~= pdata.look_ver and (now - (rec.lastBuildAt or 0) >= 3))

      if needsBuild and (now - (rec and rec.lastBuildAt or 0) >= 2) then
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

        local cur = rec.pos or { X = pdata.x, Y = pdata.y, Z = pdata.z }
        local dx, dy, dz = pdata.x - cur.X, pdata.y - cur.Y, pdata.z - cur.Z
        local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
        local alpha = (dist > 1800) and 1.0 or 0.5
        rec.pos = { X = cur.X + dx * alpha, Y = cur.Y + dy * alpha, Z = cur.Z + dz * alpha }
        rec.yaw = (dist > 1800) and pdata.yaw or lerpAngle(rec.yaw or pdata.yaw, pdata.yaw, 0.5)
        setActorTransform(rec.head, rec.pos, { Pitch = pdata.pitch or 0, Yaw = rec.yaw, Roll = pdata.roll or 0 })

        if (rec.wandTicks or 0) > 0 then
          rec.wandTicks = rec.wandTicks - 1
          if rec.wandTicks == 0 and valid(rec.wand) and rec.lumos == 0 then
            pcall(function() rec.wand:SetActorHiddenInGame(true) end)
          end
        end
        if rec.lumos == 1 and valid(rec.wand) then
          pcall(function() rec.wand:SetActorHiddenInGame(false) end)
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

        if (rec.castTicks or 0) > 0 then
          rec.castTicks = rec.castTicks - 1
          if rec.castTicks == 0 then rec.playing = nil end
        else
          local sp = pdata.speed or 0
          local vz = pdata.vz or 0
          if math.abs(vz) > 250 or pdata.flying == 1 then
            playAnim(rec, "fall")
          elseif sp < 35 then
            playAnim(rec, "idle")
          elseif sp < 310 then
            playAnim(rec, "walk", math.max(0.7, math.min(1.4, sp / 170)))
          else
            playAnim(rec, "run", math.max(0.6, math.min(1.25, sp / 670)))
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
