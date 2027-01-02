-- spell_replication.lua: Dedicated SpellReplicationManager for HogwartsP2PCoop.
-- Reproduces ORIGINAL Hogwarts Legacy Niagara / Cascade spell projectiles, muzzle flashes,
-- trails, and impact explosions locally on each client with single-instance projectile
-- tracking, 3D orientation, event_id deduplication, and natural non-blinding lighting.
local ipc = require("ipc")
local spellAssets = require("spell_assets")

local M = {}

local function valid(o) return o ~= nil and o:IsValid() end

local PL_PATH = "/Script/Engine.PointLight"
local TICK_DT = 0.0333 -- ~30 Hz (safe, crash-free UE4SS cadence)
local MAX_PROJECTILES = 10
local MAX_FLASHES = 6

local plClassCache = nil
local activeProjectiles = {}
local activeFlashes = {}
local lastEventByPeer = {}

local function getPointLightClass()
  if valid(plClassCache) then return plClassCache end
  plClassCache = StaticFindObject(PL_PATH)
  return plClassCache
end

-- Natural, non-blinding UE4 Unitless PointLight intensities (NO blinding 200k+ whiteout!)
local function spellLightingProfile(kind, spell)
  local l = tostring(spell or ""):lower()
  if l:find("avada", 1, true) then
    return { r = 0.08, g = 1.0, b = 0.25, intensity = 9500, radius = 340, speed = 3000, maxDist = 2600, burst = 11000, aoe = false }
  elseif l:find("crucio", 1, true) or l:find("imperio", 1, true) then
    return { r = 0.16, g = 0.95, b = 0.30, intensity = 7500, radius = 300, speed = 2600, maxDist = 2200, burst = 9000, aoe = false }
  elseif l:find("incendio", 1, true) then
    return { r = 1.0, g = 0.28, b = 0.05, intensity = 9000, radius = 380, speed = 900, maxDist = 420, burst = 10500, aoe = true }
  elseif l:find("confringo", 1, true) or l:find("bombarda", 1, true) then
    return { r = 1.0, g = 0.30, b = 0.06, intensity = 8500, radius = 340, speed = 2400, maxDist = 2400, burst = 11500, aoe = false }
  elseif l:find("diffindo", 1, true) or l:find("expelliarmus", 1, true) then
    return { r = 1.0, g = 0.12, b = 0.15, intensity = 7500, radius = 300, speed = 2800, maxDist = 2200, burst = 9000, aoe = false }
  elseif l:find("glacius", 1, true) or l:find("arresto", 1, true) then
    return { r = 0.22, g = 0.85, b = 1.0, intensity = 7000, radius = 300, speed = 2500, maxDist = 2000, burst = 8500, aoe = false }
  elseif l:find("levioso", 1, true) or l:find("transform", 1, true) then
    return { r = 1.0, g = 0.85, b = 0.18, intensity = 6500, radius = 290, speed = 2400, maxDist = 2000, burst = 8000, aoe = false }
  elseif l:find("accio", 1, true) or l:find("flipendo", 1, true) or l:find("depulso", 1, true) or l:find("descendo", 1, true) then
    return { r = 0.72, g = 0.26, b = 1.0, intensity = 7000, radius = 300, speed = 2500, maxDist = 2000, burst = 8500, aoe = false }
  elseif kind == "heavy" then
    return { r = 1.0, g = 0.28, b = 0.08, intensity = 7500, radius = 300, speed = 2400, maxDist = 2200, burst = 9500, aoe = false }
  end
  return { r = 1.0, g = 0.56, b = 0.18, intensity = 5000, radius = 250, speed = 2700, maxDist = 1800, burst = 6500, aoe = false }
end

local function spawnSubtleLight(world, loc, intensity, radius, r, g, b)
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

local function moveActorSmooth(actor, loc, rot)
  if not valid(actor) then return end
  local moved = false
  pcall(function()
    if actor.K2_SetActorLocationAndRotation then
      moved = actor:K2_SetActorLocationAndRotation(loc, rot, false, {}, false)
    end
  end)
  if not moved then
    pcall(function() actor:K2_SetActorLocation(loc, false, {}, false) end)
  end
end

local function moveCompSmooth(comp, loc, rot)
  if not valid(comp) then return end
  pcall(function()
    if comp.K2_SetWorldLocationAndRotation then
      comp:K2_SetWorldLocationAndRotation(loc, rot, false, {}, false)
    elseif comp.K2_SetWorldLocation then
      comp:K2_SetWorldLocation(loc, false, {}, false)
    end
  end)
end

local function spawnImpactFlash(world, loc, intensity, radius, r, g, b, ticks)
  if #activeFlashes >= MAX_FLASHES then
    local old = table.remove(activeFlashes, 1)
    pcall(function() if old and valid(old.light) then old.light:K2_DestroyActor() end end)
  end
  local light = spawnSubtleLight(world, loc, intensity, radius, r, g, b)
  if light then
    activeFlashes[#activeFlashes + 1] = { light = light, ticks = ticks, maxTicks = ticks, intensity = intensity }
  end
end

local function vectorToRot(dx, dy, dz)
  local horiz = math.sqrt(dx * dx + dy * dy)
  local yaw = math.deg(math.atan(dy, dx))
  local pitch = math.deg(math.atan(dz, math.max(horiz, 1e-4)))
  return { Pitch = pitch, Yaw = yaw, Roll = 0.0 }
end

local function destroyProjectile(p)
  if not p then return end
  spellAssets.destroyComponent(p.vfxComp)
  pcall(function() if valid(p.light) then p.light:K2_DestroyActor() end end)
end

-- Handle a replicated spell event with strict event_id deduplication.
-- Returns (accepted, profile) so the caller can synchronize cast animations to the same event_id.
function M.handleReplicatedCast(world, casterRec, ev)
  if not (valid(world) and casterRec and ev and ev.seq) then return false, nil end
  local pid = casterRec.pid
  local seq = tonumber(ev.seq) or 0
  if seq <= 0 then return false, nil end
  local prev = lastEventByPeer[pid] or 0
  -- Handle sequence wrap-around (60000 -> 1) while rejecting duplicates & out-of-order stale packets
  if seq == prev or (seq < prev and (prev - seq) < 30000) then
    return false, nil
  end
  lastEventByPeer[pid] = seq

  local kind = ev.kind or "light"
  local spell = ev.spell or ""
  if kind == "lumos" then
    return true, nil
  end

  local prof = spellLightingProfile(kind, spell)
  casterRec.flashColor = { prof.r, prof.g, prof.b }

  -- Determine safe cast origin (NEVER spawn at world origin 0,0,0!)
  local ox, oy, oz = nil, nil, nil
  if ev.ox and ev.oy and (math.abs(ev.ox) + math.abs(ev.oy)) > 10.0 then
    ox, oy, oz = ev.ox, ev.oy, ev.oz
  elseif valid(casterRec.head) and casterRec.wandSocket then
    local sloc = nil
    pcall(function() sloc = casterRec.head.SkeletalMeshComponent:GetSocketLocation(FName(casterRec.wandSocket)) end)
    if sloc and (math.abs(sloc.X) + math.abs(sloc.Y)) > 10.0 then
      ox, oy, oz = sloc.X, sloc.Y, sloc.Z
    end
  end
  if not ox and casterRec.pos then
    local fwdRad = math.rad((casterRec.yaw or 0) + 90.0)
    ox = casterRec.pos.X + math.cos(fwdRad) * 55.0
    oy = casterRec.pos.Y + math.sin(fwdRad) * 55.0
    oz = casterRec.pos.Z + 128.0
  end
  if not ox then return false, prof end

  local originLoc = { X = ox, Y = oy, Z = oz }

  -- If incoming cast didn't include VFX paths (e.g. GhostPeer or remote peer), resolve locally from loaded Niagara/Cascade assets!
  local muzzlePath = ev.muzzle_fx or ""
  local projPath = ev.proj_fx or ""
  local impactPath = ev.impact_fx or ""
  if muzzlePath == "" and projPath == "" and impactPath == "" then
    local resolved = spellAssets.resolveFromSpellTool(spell ~= "" and spell or kind, nil)
    muzzlePath = resolved.muzzle or ""
    projPath = resolved.proj or ""
    impactPath = resolved.impact or ""
  end

  -- 1. Spawn original Hogwarts Legacy muzzle VFX attached to WandSocket (if resolved)
  if muzzlePath ~= "" and valid(casterRec.head) then
    local attached = spellAssets.spawnAttached(muzzlePath, casterRec.head.SkeletalMeshComponent, casterRec.wandSocket or "WandSocket", true)
    if not valid(attached) then
      spellAssets.spawnAtLocation(world, muzzlePath, originLoc, { Pitch = 0, Yaw = casterRec.yaw or 0, Roll = 0 }, 1.0, true)
    end
  end

  -- 2. Utility / Protego / Close-range AoE (Incendio)
  if kind == "utility" then
    casterRec.utilTicks = 16
    if projPath ~= "" then
      spellAssets.spawnAtLocation(world, projPath, originLoc, { Pitch = 0, Yaw = casterRec.yaw or 0, Roll = 0 }, 1.0, true)
    end
    spawnImpactFlash(world, originLoc, 5500, 360, 0.65, 0.88, 1.0, 10)
    return true, prof
  elseif kind == "protego" then
    casterRec.protegoTicks = 30
    local shieldFx = (projPath ~= "") and projPath or "/Game/VFX/Particles/Magic/Protego/VFX_NS_Protego_Avatar_Activate_V3.VFX_NS_Protego_Avatar_Activate_V3"
    local chestLoc = { X = casterRec.pos.X, Y = casterRec.pos.Y, Z = casterRec.pos.Z + 95.0 }
    if valid(casterRec.head) then
      -- Attach Protego dome at chest height (Z+95) so it surrounds the whole wizard cleanly!
      local spawned = spellAssets.spawnAttached(shieldFx, casterRec.head.SkeletalMeshComponent, "None", true, { X = 0, Y = 0, Z = 95 })
      if not valid(spawned) then
        spellAssets.spawnAtLocation(world, shieldFx, chestLoc, { Pitch = 0, Yaw = casterRec.yaw or 0, Roll = 0 }, 1.0, true)
      end
    end
    spawnImpactFlash(world, chestLoc, 9000, 380, 0.18, 0.65, 1.0, 22)
    return true, prof
  elseif prof.aoe then
    casterRec.flashTicks = 8
    local fwdRad = math.rad((casterRec.yaw or 0) + 90.0)
    local aoeLoc = { X = ox + math.cos(fwdRad) * 140.0, Y = oy + math.sin(fwdRad) * 140.0, Z = oz }
    local aoeRot = { Pitch = 0, Yaw = (casterRec.yaw or 0) + 90.0, Roll = 0 }
    local fxPath = (projPath ~= "") and projPath or impactPath
    if fxPath ~= "" then
      spellAssets.spawnAtLocation(world, fxPath, aoeLoc, aoeRot, 1.0, true)
    end
    spawnImpactFlash(world, aoeLoc, prof.burst, prof.radius, prof.r, prof.g, prof.b, 12)
    return true, prof
  end

  -- 3. Projectile spell: compute 3D direction, orientation, and single-instance projectile
  casterRec.flashTicks = 6
  local fwdRad = math.rad((casterRec.yaw or 0) + 90.0)
  local dx, dy, dz
  if ev.tx and ev.ty and (math.abs(ev.tx) + math.abs(ev.ty)) > 10.0 then
    dx, dy, dz = ev.tx - ox, ev.ty - oy, (ev.tz or oz) - oz
  else
    dx, dy, dz = math.cos(fwdRad) * prof.maxDist, math.sin(fwdRad) * prof.maxDist, 0.0
  end
  local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
  if dist < 20.0 then
    dx, dy, dz, dist = math.cos(fwdRad) * prof.maxDist, math.sin(fwdRad) * prof.maxDist, 0.0, prof.maxDist
  end
  local travelDist = math.min(dist, prof.maxDist)
  local dirX, dirY, dirZ = dx / dist, dy / dist, dz / dist
  local rot = vectorToRot(dirX, dirY, dirZ)
  local totalTicks = math.max(5, math.min(36, math.ceil((travelDist / prof.speed) / TICK_DT)))

  if #activeProjectiles >= MAX_PROJECTILES then
    local old = table.remove(activeProjectiles, 1)
    destroyProjectile(old)
  end

  -- Spawn original Hogwarts Legacy Niagara/Cascade projectile system (one instance, moved smoothly!)
  local vfxComp = nil
  if projPath ~= "" then
    vfxComp = spellAssets.spawnAtLocation(world, projPath, originLoc, rot, 1.0, false)
  end
  local light = spawnSubtleLight(world, originLoc, prof.intensity, prof.radius, prof.r, prof.g, prof.b)

  activeProjectiles[#activeProjectiles + 1] = {
    eventId = seq,
    casterPid = pid,
    spell = spell,
    vfxComp = vfxComp,
    light = light,
    x = ox, y = oy, z = oz,
    vx = dirX * prof.speed, vy = dirY * prof.speed, vz = dirZ * prof.speed,
    rot = rot,
    ticks = totalTicks,
    impactFx = impactPath,
    r = prof.r, g = prof.g, b = prof.b,
    burst = prof.burst, radius = prof.radius,
  }
  return true, prof
end

function M.tick(world)
  for i = #activeProjectiles, 1, -1 do
    local p = activeProjectiles[i]
    p.ticks = p.ticks - 1
    if p.ticks <= 0 then
      local impactLoc = { X = p.x, Y = p.y, Z = p.z }
      if valid(world) then
        if p.impactFx ~= "" then
          spellAssets.spawnAtLocation(world, p.impactFx, impactLoc, p.rot, 1.0, true)
        end
        spawnImpactFlash(world, impactLoc, p.burst, p.radius + 60, p.r, p.g, p.b, 6)
      end
      destroyProjectile(p)
      table.remove(activeProjectiles, i)
    else
      p.x = p.x + p.vx * TICK_DT
      p.y = p.y + p.vy * TICK_DT
      p.z = p.z + p.vz * TICK_DT
      local loc = { X = p.x, Y = p.y, Z = p.z }
      moveCompSmooth(p.vfxComp, loc, p.rot)
      moveActorSmooth(p.light, loc, p.rot)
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
        if valid(lc) then lc:SetIntensity(f.intensity * ratio) end
      end)
    end
  end
end

function M.clearAll()
  for _, p in ipairs(activeProjectiles) do
    destroyProjectile(p)
  end
  for _, f in ipairs(activeFlashes) do
    pcall(function() if valid(f.light) then f.light:K2_DestroyActor() end end)
  end
  activeProjectiles = {}
  activeFlashes = {}
  lastEventByPeer = {}
end

return M
