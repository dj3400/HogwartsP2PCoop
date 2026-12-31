-- ============================================================================
-- antigravity_spell.lua - Custom "Antigravity" Spell / Effect for UE4SS 3.0.1
-- Designed for Hogwarts Legacy & HogwartsP2PCoop (1-4 Player P2P Co-op)
-- ============================================================================
-- Features:
--   1. Targeting & Physics:
--      - Camera forward line-trace targeting with closest-actor cone fallback
--        (NPCs, hostile enemies, physics props/ragdolls, and remote player proxies).
--      - Zeroes / lowers UCharacterMovementComponent GravityScale (0.0) and
--        applies a gentle upward velocity FVector(0, 0, 150) + weightless drift.
--      - Disables gravity on UPrimitiveComponent / Mesh components for props
--        and ragdolls via SetEnableGravity(false).
--   2. Visuals & VFX:
--      - Spawns a floating Niagara / Cascade vortex effect (auto-discovered
--        from Levioso/Force SpellTools or configured asset paths) attached to
--        the target, plus a subtle pulsing blue/purple PointLight aura.
--      - Applies gentle rotation/spin and sinusoidal swaying while floating.
--   3. HogwartsP2PCoop Multiplayer Sync:
--      - Activation/deactivation hook system.
--      - Atomic IPC + P2P packet serialization (Actor ID, Location,
--        Antigravity_Active: true/false, Duration) compatible with ipc.lua
--        and p2p_daemon.py.
--      - Remote peer packet receiver that resolves matching proxy/world actors
--        and replicates identical physics, velocity, spin, and VFX.
--   4. Deactivation & Smooth Gravity Restoration:
--      - Configurable duration (default 5.0 seconds).
--      - Smoothly restores GravityScale back to original (1.0), re-enables
--        physics gravity, destroys VFX/lights, and lets the target fall naturally.
-- ============================================================================

local M = {}

-- ----------------------------------------------------------------------------
-- Optional HogwartsP2PCoop module integrations (safe fallback if run standalone)
-- ----------------------------------------------------------------------------
local okIpc, ipc = pcall(require, "ipc")
if not okIpc then ipc = nil end

local okSpellAssets, spellAssets = pcall(require, "spell_assets")
if not okSpellAssets then spellAssets = nil end

local okRemote, remotePlayer = pcall(require, "remote_player")
if not okRemote then remotePlayer = nil end

-- ----------------------------------------------------------------------------
-- Configuration
-- ----------------------------------------------------------------------------
M.CONFIG = {
  -- Hotkey (F4 avoids HogwartsP2PCoop's F5-F11 bindings)
  DEBUG_KEY              = Key and Key.F4 or nil,

  -- Also trigger automatically when casting matching spells (set to {} to disable)
  TRIGGER_SPELLS         = { "levioso", "antigravity" },

  -- Duration & Physics
  DURATION_SEC           = 5.0,    -- Total float duration before gravity returns
  RESTORE_BLEND_SEC      = 0.35,   -- Smooth gravity scale ramp back to 1.0
  GRAVITY_SCALE          = 0.0,    -- 0.0 = weightless, slightly negative = upward pull
  DEFAULT_GRAVITY_SCALE  = 1.0,
  UPWARD_VELOCITY_Z      = 150.0,  -- Initial & gentle float upward speed (cm/s)
  DRIFT_Z_TARGET         = 45.0,   -- Sustained gentle upward drift speed (cm/s)
  HORIZONTAL_DAMPING     = 0.92,   -- Gentle air drag on X/Y while weightless
  MAX_RISE_HEIGHT_CM     = 320.0,  -- Soft ceiling above start Z so targets stay visible

  -- Visual Sway / Spin
  SPIN_DEG_PER_SEC       = 42.0,   -- Gentle yaw spin while floating
  SWAY_AMPLITUDE_DEG     = 7.5,    -- Gentle pitch/roll sway angle
  SWAY_FREQ_RAD          = 2.6,    -- Sway oscillation speed

  -- Targeting
  TRACE_DISTANCE         = 2600.0, -- Camera trace range (cm)
  FALLBACK_SEARCH_RADIUS = 1800.0, -- Closest-target fallback radius (cm)
  FALLBACK_MIN_DOT       = 0.65,   -- Camera forward cone threshold (~49 deg)
  REMOTE_MATCH_RADIUS    = 500.0,  -- Max distance to match a remote peer's target actor

  -- VFX & Aura Lighting (blue/purple floating vortex)
  LIGHT_COLOR            = { R = 0.48, G = 0.22, B = 1.0, A = 1.0 },
  LIGHT_INTENSITY        = 5500.0,
  LIGHT_RADIUS           = 260.0,
  VFX_SCALE              = 1.0,

  -- Candidate Hogwarts Legacy Niagara / Cascade paths (first valid loaded wins).
  -- If none are resident, we also scan live Levioso/Force SpellTools via spell_assets.
  VFX_ASSET_CANDIDATES   = {
    "/Game/VFX/Niagara/Spells/Levioso/NS_Levioso_Loop.NS_Levioso_Loop",
    "/Game/VFX/Niagara/Spells/Levioso/NS_Levioso_Target.NS_Levioso_Target",
    "/Game/VFX/Particles/Spells/Levioso/P_Levioso_Loop.P_Levioso_Loop",
    "/Game/VFX/Niagara/Spells/Accio/NS_Accio_Loop.NS_Accio_Loop",
  },

  -- Tick interval (30 Hz to match HogwartsP2PCoop main loop)
  TICK_INTERVAL_MS       = 33,
}

-- ----------------------------------------------------------------------------
-- Internal State & Engine Object Caches
-- ----------------------------------------------------------------------------
local activeEffects      = {} -- [actorAddr] = EffectRecord
local restoringEffects   = {} -- [actorAddr] = RestoreRecord (smooth gravity ramp)
local activationHooks    = {} -- Array of callbacks(eventPayload)
local handledRemoteSeq   = {} -- [peerId] = lastProcessedSeq
local localEventSeq      = 0
local hooksRegistered    = false
local standaloneStarted  = false
local cachedVfxPath      = nil

-- Cached UClass / CDO references
local engineCache = {
  checked         = false,
  kismetSysLib    = nil,
  niagaraLib      = nil,
  gameplayStatics = nil,
  niagaraClass    = nil,
  cascadeClass    = nil,
  primCompClass   = nil,
  pointLightClass = nil,
}

-- ----------------------------------------------------------------------------
-- Utility & Safety Helpers
-- ----------------------------------------------------------------------------
local function valid(obj)
  return obj ~= nil and obj:IsValid()
end

local function log(msg)
  local line = "[Antigravity] " .. tostring(msg)
  if ipc and ipc.log then
    ipc.log(line)
  else
    print(line .. "\n")
  end
end

local function unwrapParam(item)
  if item == nil then return nil end
  local unwrapped = item
  pcall(function()
    if type(item) == "userdata" and item.get then
      unwrapped = item:get()
    end
  end)
  return unwrapped
end

local function getActorAddress(actor)
  if not valid(actor) then return nil end
  local addr = nil
  pcall(function() addr = actor:GetAddress() end)
  return addr
end

local function getActorLocationSafe(actor)
  if not valid(actor) then return nil end
  local loc = nil
  pcall(function() loc = actor:K2_GetActorLocation() end)
  if loc and loc.X ~= nil and loc.Y ~= nil and loc.Z ~= nil then
    return { X = loc.X, Y = loc.Y, Z = loc.Z }
  end
  return nil
end

local function getActorRotationSafe(actor)
  if not valid(actor) then return { Pitch = 0.0, Yaw = 0.0, Roll = 0.0 } end
  local rot = nil
  pcall(function() rot = actor:K2_GetActorRotation() end)
  if rot then
    return { Pitch = rot.Pitch or 0.0, Yaw = rot.Yaw or 0.0, Roll = rot.Roll or 0.0 }
  end
  return { Pitch = 0.0, Yaw = 0.0, Roll = 0.0 }
end

local function dist3D(a, b)
  local dx = (a.X or 0) - (b.X or 0)
  local dy = (a.Y or 0) - (b.Y or 0)
  local dz = (a.Z or 0) - (b.Z or 0)
  return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function ensureEngineCache()
  if engineCache.checked then return end
  engineCache.checked = true
  pcall(function() engineCache.kismetSysLib    = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary") end)
  pcall(function() engineCache.niagaraLib      = StaticFindObject("/Script/Niagara.Default__NiagaraFunctionLibrary") end)
  pcall(function() engineCache.gameplayStatics = StaticFindObject("/Script/Engine.Default__GameplayStatics") end)
  pcall(function() engineCache.niagaraClass    = StaticFindObject("/Script/Niagara.NiagaraSystem") end)
  pcall(function() engineCache.cascadeClass    = StaticFindObject("/Script/Engine.ParticleSystem") end)
  pcall(function() engineCache.primCompClass   = StaticFindObject("/Script/Engine.PrimitiveComponent") end)
  pcall(function() engineCache.pointLightClass = StaticFindObject("/Script/Engine.PointLight") end)
end

local function getLocalPlayerAndController()
  local pc = FindFirstOf("PlayerController")
  if not valid(pc) then return nil, nil end
  local pawn = nil
  pcall(function() pawn = pc.Pawn end)
  if not valid(pawn) then return nil, pc end
  return pawn, pc
end

-- Build a deterministic, network-friendly Actor ID string
local function buildActorId(actor)
  if not valid(actor) then return "unknown" end
  local fname, cname = "", ""
  pcall(function() fname = actor:GetFName():ToString() end)
  pcall(function() cname = actor:GetClass():GetFName():ToString() end)

  -- Check if this actor belongs to a HogwartsP2PCoop remote peer proxy
  if remotePlayer and remotePlayer.getSummary then
    local loc = getActorLocationSafe(actor)
    if loc then
      local okSum, summary = pcall(remotePlayer.getSummary)
      if okSum and summary then
        for _, p in ipairs(summary) do
          local d = dist3D(loc, { X = p.x, Y = p.y, Z = p.z })
          if d < 120.0 then
            return "peer:" .. tostring(p.pid)
          end
        end
      end
    end
  end

  local cleanClass = tostring(cname):gsub("[^%w_]", "")
  local cleanName  = tostring(fname):gsub("[^%w_]", "")
  if cleanName ~= "" then
    return cleanClass .. ":" .. cleanName
  end
  return cleanClass ~= "" and cleanClass or "Actor"
end

-- ----------------------------------------------------------------------------
-- Section 1: Targeting (Line Trace + Closest Target Fallback)
-- ----------------------------------------------------------------------------
local function getCameraBasis(pc, pawn)
  local origin = nil
  local forward = nil

  pcall(function()
    if valid(pc) and valid(pc.PlayerCameraManager) then
      local cm = pc.PlayerCameraManager
      local loc = cm:GetCameraLocation()
      local rot = cm:GetCameraRotation()
      if loc and rot then
        origin = { X = loc.X, Y = loc.Y, Z = loc.Z }
        local pitchRad = math.rad(rot.Pitch or 0.0)
        local yawRad   = math.rad(rot.Yaw or 0.0)
        local cp       = math.cos(pitchRad)
        forward = {
          X = cp * math.cos(yawRad),
          Y = cp * math.sin(yawRad),
          Z = math.sin(pitchRad),
        }
      end
    end
  end)

  if not origin and valid(pawn) then
    local pLoc = getActorLocationSafe(pawn)
    local pRot = getActorRotationSafe(pawn)
    if pLoc then
      origin = { X = pLoc.X, Y = pLoc.Y, Z = pLoc.Z + 70.0 }
      local yawRad = math.rad(pRot.Yaw or 0.0)
      forward = { X = math.cos(yawRad), Y = math.sin(yawRad), Z = 0.0 }
    end
  end

  return origin, forward
end

-- Attempt a UE4 UKismetSystemLibrary:LineTraceSingle from the player's camera
local function traceTargetActor(world, pawn, pc)
  ensureEngineCache()
  if not (valid(world) and valid(engineCache.kismetSysLib)) then return nil end

  local origin, forward = getCameraBasis(pc, pawn)
  if not (origin and forward) then return nil end

  -- Offset start slightly forward so we don't hit the local player's own capsule
  local startLoc = {
    X = origin.X + forward.X * 120.0,
    Y = origin.Y + forward.Y * 120.0,
    Z = origin.Z + forward.Z * 120.0,
  }
  local endLoc = {
    X = origin.X + forward.X * M.CONFIG.TRACE_DISTANCE,
    Y = origin.Y + forward.Y * M.CONFIG.TRACE_DISTANCE,
    Z = origin.Z + forward.Z * M.CONFIG.TRACE_DISTANCE,
  }

  local hitActor = nil
  local outHit = {}
  local ignoreList = valid(pawn) and { pawn } or {}
  local myAddr = getActorAddress(pawn)

  pcall(function()
    if engineCache.kismetSysLib.LineTraceSingle then
      local hit = engineCache.kismetSysLib:LineTraceSingle(
        world,
        startLoc,
        endLoc,
        0,          -- ETraceTypeQuery::TraceTypeQuery1 (Visibility)
        false,      -- bTraceComplex
        ignoreList, -- ActorsToIgnore
        0,          -- EDrawDebugTrace::None
        outHit,
        true,       -- bIgnoreSelf
        { R = 0.5, G = 0.2, B = 1.0, A = 1.0 },
        { R = 0.2, G = 1.0, B = 0.5, A = 1.0 },
        0.0
      )
      if hit and outHit then
        local a = outHit.Actor
        if a and type(a) == "userdata" and a.Get then
          pcall(function() a = a:Get() end) -- TWeakObjectPtr unwrap
        end
        if valid(a) and getActorAddress(a) ~= myAddr then
          hitActor = a
        end
      end
    end
  end)

  return valid(hitActor) and hitActor or nil
end

-- Check if a candidate actor is a valid character, remote proxy, or physics prop
local function isTargetableActor(actor, myAddr)
  if not valid(actor) then return false end
  if myAddr and getActorAddress(actor) == myAddr then return false end

  local hidden = false
  pcall(function() hidden = (actor.bHidden == true) end)
  if hidden then return false end

  -- 1. Any Character with a valid CharacterMovementComponent
  local hasCharMove = false
  pcall(function()
    local cm = (actor.GetCharacterMovement and actor:GetCharacterMovement()) or actor.CharacterMovement
    if valid(cm) then hasCharMove = true end
  end)
  if hasCharMove then return true end

  -- 2. Any actor with a physics-simulating UPrimitiveComponent (props/ragdolls)
  local hasPhysics = false
  pcall(function()
    local rc = actor.RootComponent
    if valid(rc) and rc.IsSimulatingPhysics and rc:IsSimulatingPhysics() then
      hasPhysics = true
    end
  end)
  if hasPhysics then return true end

  -- 3. HogwartsP2PCoop remote player proxy (SkeletalMeshActor)
  local isSma = false
  pcall(function()
    local cn = actor:GetClass():GetFName():ToString()
    if cn == "SkeletalMeshActor" and valid(actor.SkeletalMeshComponent) then
      isSma = true
    end
  end)
  return isSma
end

-- Fallback: Find closest targetable actor in front of the player's camera
local function findClosestTargetActor(pawn, pc)
  if not valid(pawn) then return nil end
  local origin, forward = getCameraBasis(pc, pawn)
  local myLoc  = getActorLocationSafe(pawn)
  local myAddr = getActorAddress(pawn)
  if not (origin and forward and myLoc) then return nil end

  local searchClasses = {
    "Enemy_Character",
    "Biped_Character",
    "Character",
    "SkeletalMeshActor",
    "StaticMeshActor",
  }

  local bestActor = nil
  local bestScore = math.huge
  local visited   = {}

  for _, className in ipairs(searchClasses) do
    local list = nil
    pcall(function() list = FindAllOf(className) end)
    for _, actor in ipairs(list or {}) do
      local addr = getActorAddress(actor)
      if addr and not visited[addr] then
        visited[addr] = true
        if isTargetableActor(actor, myAddr) then
          local loc = getActorLocationSafe(actor)
          if loc then
            local d = dist3D(myLoc, loc)
            if d > 30.0 and d <= M.CONFIG.FALLBACK_SEARCH_RADIUS then
              local dx = loc.X - origin.X
              local dy = loc.Y - origin.Y
              local dz = loc.Z - origin.Z
              local len = math.sqrt(dx * dx + dy * dy + dz * dz)
              if len > 1.0 then
                local dot = (dx * forward.X + dy * forward.Y + dz * forward.Z) / len
                if dot >= M.CONFIG.FALLBACK_MIN_DOT then
                  -- Favor actors closer to the crosshair center and nearer to the player
                  local score = d * (1.5 - dot)
                  if score < bestScore then
                    bestScore = score
                    bestActor = actor
                  end
                end
              end
            end
          end
        end
      end
    end
  end

  return valid(bestActor) and bestActor or nil
end

function M.findTargetActor(world, pawn, pc)
  local traced = traceTargetActor(world, pawn, pc)
  if valid(traced) and isTargetableActor(traced, getActorAddress(pawn)) then
    return traced
  end
  return findClosestTargetActor(pawn, pc)
end

-- ----------------------------------------------------------------------------
-- Section 2: Physics & Movement Manipulation
-- ----------------------------------------------------------------------------
local function getCharacterMovementSafe(target)
  if not valid(target) then return nil end
  local cm = nil
  pcall(function()
    if target.GetCharacterMovement then
      cm = target:GetCharacterMovement()
    end
  end)
  if valid(cm) then return cm end
  pcall(function() cm = target.CharacterMovement end)
  return valid(cm) and cm or nil
end

local function setGravityScaleSafe(cm, scale)
  if not valid(cm) then return false end
  local ok = false
  -- Support both SetGravityScale(float) method and direct GravityScale UPROPERTY
  pcall(function()
    if cm.SetGravityScale then
      cm:SetGravityScale(scale)
      ok = true
    end
  end)
  pcall(function()
    cm.GravityScale = scale
    ok = true
  end)
  return ok
end

local function getGravityScaleSafe(cm)
  if not valid(cm) then return M.CONFIG.DEFAULT_GRAVITY_SCALE end
  local g = M.CONFIG.DEFAULT_GRAVITY_SCALE
  pcall(function()
    if cm.GravityScale ~= nil then
      g = tonumber(cm.GravityScale) or M.CONFIG.DEFAULT_GRAVITY_SCALE
    end
  end)
  return g
end

-- Collect all UPrimitiveComponents (including RootComponent and Mesh) on an actor
local function collectPrimitiveComponents(target)
  ensureEngineCache()
  local comps = {}
  local seen  = {}

  local function addComp(c)
    local o = unwrapParam(c)
    if not valid(o) then return end
    local addr = getActorAddress(o)
    if addr and not seen[addr] then
      seen[addr] = true
      comps[#comps + 1] = o
    end
  end

  if valid(engineCache.primCompClass) then
    pcall(function()
      local raw = target:K2_GetComponentsByClass(engineCache.primCompClass)
      for _, c in ipairs(raw or {}) do
        addComp(c)
      end
    end)
  end

  pcall(function() addComp(target.RootComponent) end)
  pcall(function() addComp(target.Mesh) end)
  pcall(function() addComp(target.SkeletalMeshComponent) end)
  pcall(function() addComp(target.StaticMeshComponent) end)

  return comps
end

local function setPrimitiveGravitySafe(comp, enabled)
  if not valid(comp) then return end
  pcall(function()
    if comp.SetEnableGravity then
      comp:SetEnableGravity(enabled)
    elseif comp.bEnableGravity ~= nil then
      comp.bEnableGravity = enabled
    end
  end)
end

-- Apply antigravity physics state to a Character or Physical Prop/Ragdoll
local function applyAntigravityPhysics(rec)
  local target = rec.actor
  if not valid(target) then return end

  -- A) Character Movement Component (NPCs, Enemies, Local Player)
  local cm = getCharacterMovementSafe(target)
  if valid(cm) then
    rec.charMove = cm
    rec.origGravityScale = getGravityScaleSafe(cm)
    pcall(function() rec.origMovementMode = tonumber(cm.MovementMode) or 1 end)

    -- 1. Set gravity scale to 0.0 (or configured negative value)
    setGravityScaleSafe(cm, M.CONFIG.GRAVITY_SCALE)

    -- 2. Detach from floor (MOVE_Falling = 3) so upward velocity lifts them smoothly
    pcall(function()
      if cm.SetMovementMode then
        cm:SetMovementMode(3, 0) -- EMovementMode::MOVE_Falling
      end
    end)

    -- 3. Apply gentle upward velocity FVector(0, 0, 150)
    local upVel = { X = 0.0, Y = 0.0, Z = M.CONFIG.UPWARD_VELOCITY_Z }
    local launched = false
    pcall(function()
      if target.LaunchCharacter then
        target:LaunchCharacter(upVel, false, true) -- Override Z velocity cleanly
        launched = true
      end
    end)
    if not launched then
      pcall(function()
        local cur = cm.Velocity
        cm.Velocity = {
          X = (cur and cur.X or 0.0) * 0.5,
          Y = (cur and cur.Y or 0.0) * 0.5,
          Z = M.CONFIG.UPWARD_VELOCITY_Z,
        }
      end)
    end
  end

  -- B) Physical Props & Ragdolls (UPrimitiveComponent / Mesh)
  local prims = collectPrimitiveComponents(target)
  rec.savedPrimitives = {}

  for _, comp in ipairs(prims) do
    local wasGravityOn = true
    local isSimulating = false
    pcall(function()
      if comp.IsGravityEnabled then wasGravityOn = (comp:IsGravityEnabled() == true) end
    end)
    pcall(function()
      if comp.IsSimulatingPhysics then isSimulating = (comp:IsSimulatingPhysics() == true) end
    end)

    -- Disable gravity on primitive components (always safe for ragdolls & props)
    if isSimulating or not valid(cm) then
      setPrimitiveGravitySafe(comp, false)
      rec.savedPrimitives[#rec.savedPrimitives + 1] = {
        comp = comp,
        wasGravityOn = wasGravityOn,
        wasSimulating = isSimulating,
      }

      if isSimulating then
        pcall(function()
          if comp.SetPhysicsLinearVelocity then
            comp:SetPhysicsLinearVelocity(
              { X = 0.0, Y = 0.0, Z = M.CONFIG.UPWARD_VELOCITY_Z },
              false,
              FName("None")
            )
          elseif comp.AddImpulse then
            comp:AddImpulse(
              { X = 0.0, Y = 0.0, Z = M.CONFIG.UPWARD_VELOCITY_Z },
              FName("None"),
              true -- bVelChange = true (mass-independent)
            )
          end
        end)
      end
    end
  end
end

-- ----------------------------------------------------------------------------
-- Section 3: Visuals & VFX (Niagara/Cascade Floating Vortex + Glowing Aura)
-- ----------------------------------------------------------------------------
local function resolveFloatingVfxPath()
  if cachedVfxPath and cachedVfxPath ~= "" then
    return cachedVfxPath
  end

  -- 1. Try configured Niagara / Cascade asset paths
  if spellAssets and spellAssets.loadAsset then
    for _, path in ipairs(M.CONFIG.VFX_ASSET_CANDIDATES) do
      local asset = spellAssets.loadAsset(path)
      if valid(asset) then
        cachedVfxPath = path
        return cachedVfxPath
      end
    end
  else
    for _, path in ipairs(M.CONFIG.VFX_ASSET_CANDIDATES) do
      local asset = nil
      pcall(function() asset = StaticFindObject(path) end)
      if valid(asset) then
        cachedVfxPath = path
        return cachedVfxPath
      end
    end
  end

  -- 2. Dynamically inspect loaded Levioso / Accio SpellTools via spell_assets.lua
  if spellAssets and spellAssets.resolveFromSpellTool then
    pcall(function()
      for _, st in ipairs(FindAllOf("SpellTool") or {}) do
        if valid(st) then
          local cn = ""
          pcall(function() cn = st:GetClass():GetFName():ToString():lower() end)
          if cn:find("levioso", 1, true) or cn:find("accio", 1, true) then
            local vfx = spellAssets.resolveFromSpellTool(cn, st)
            local picked = (vfx.proj ~= "" and vfx.proj)
              or (vfx.impact ~= "" and vfx.impact)
              or (vfx.muzzle ~= "" and vfx.muzzle)
            if picked and picked ~= "" then
              cachedVfxPath = picked
              log("Discovered floating VFX asset: " .. cachedVfxPath)
              return
            end
          end
        end
      end
    end)
  end

  return cachedVfxPath
end

local function spawnFloatingVfx(world, target)
  ensureEngineCache()
  local vfxComp = nil
  local lightActor = nil

  -- Choose best attach component (Mesh for characters, RootComponent for props)
  local attachComp = nil
  pcall(function()
    if valid(target.Mesh) then attachComp = target.Mesh
    elseif valid(target.SkeletalMeshComponent) then attachComp = target.SkeletalMeshComponent
    elseif valid(target.RootComponent) then attachComp = target.RootComponent end
  end)

  -- 1. Spawn Niagara / Cascade vortex attached to target
  local vfxPath = resolveFloatingVfxPath()
  if vfxPath and vfxPath ~= "" and valid(attachComp) then
    if spellAssets and spellAssets.spawnAttached then
      vfxComp = spellAssets.spawnAttached(vfxPath, attachComp, "None", false)
    else
      local sys = nil
      pcall(function() sys = StaticFindObject(vfxPath) end)
      if valid(sys) then
        local zeroLoc = { X = 0.0, Y = 0.0, Z = 0.0 }
        local zeroRot = { Pitch = 0.0, Yaw = 0.0, Roll = 0.0 }
        local oneScale = { X = M.CONFIG.VFX_SCALE, Y = M.CONFIG.VFX_SCALE, Z = M.CONFIG.VFX_SCALE }
        if valid(engineCache.niagaraClass) and sys:IsA(engineCache.niagaraClass)
          and valid(engineCache.niagaraLib) and engineCache.niagaraLib.SpawnSystemAttached then
          pcall(function()
            vfxComp = engineCache.niagaraLib:SpawnSystemAttached(
              sys, attachComp, FName("None"), zeroLoc, zeroRot, 0, false, true, 0, true
            )
          end)
        elseif valid(engineCache.cascadeClass) and sys:IsA(engineCache.cascadeClass)
          and valid(engineCache.gameplayStatics) and engineCache.gameplayStatics.SpawnEmitterAttached then
          pcall(function()
            vfxComp = engineCache.gameplayStatics:SpawnEmitterAttached(
              sys, attachComp, FName("None"), zeroLoc, zeroRot, oneScale, 0, false, 0, true
            )
          end)
        end
      end
    end
  end

  -- 2. Spawn subtle glowing blue/purple PointLight aura that tracks the target
  if valid(world) and valid(engineCache.pointLightClass) then
    local loc = getActorLocationSafe(target)
    if loc then
      pcall(function()
        local a = world:SpawnActor(engineCache.pointLightClass, loc, { Pitch = 0, Yaw = 0, Roll = 0 })
        if valid(a) then
          pcall(function() a:SetActorEnableCollision(false) end)
          local rc = a.RootComponent
          if valid(rc) then pcall(function() rc:SetMobility(2) end) end
          local lc = a.PointLightComponent or a.LightComponent
          if valid(lc) then
            pcall(function() lc:SetMobility(2) end)
            pcall(function() lc:SetCastShadows(false) end)
            pcall(function() lc:SetIntensity(M.CONFIG.LIGHT_INTENSITY) end)
            pcall(function() lc:SetAttenuationRadius(M.CONFIG.LIGHT_RADIUS) end)
            pcall(function() lc:SetLightColor(M.CONFIG.LIGHT_COLOR, true) end)
            pcall(function() lc:SetVisibility(true, true) end)
          end
          lightActor = a
        end
      end)
    end
  end

  return valid(vfxComp) and vfxComp or nil, valid(lightActor) and lightActor or nil
end

local function cleanupVfx(rec)
  if not rec then return end
  if valid(rec.vfxComp) then
    if spellAssets and spellAssets.destroyComponent then
      spellAssets.destroyComponent(rec.vfxComp)
    else
      pcall(function() if rec.vfxComp.Deactivate then rec.vfxComp:Deactivate() end end)
      pcall(function() if rec.vfxComp.K2_DestroyComponent then rec.vfxComp:K2_DestroyComponent(rec.vfxComp) end end)
    end
  end
  if valid(rec.lightActor) then
    pcall(function() rec.lightActor:K2_DestroyActor() end)
  end
  rec.vfxComp = nil
  rec.lightActor = nil
end

-- ----------------------------------------------------------------------------
-- Section 4: Multiplayer Sync / Networking (HogwartsP2PCoop)
-- ----------------------------------------------------------------------------

-- Register external callbacks to observe Antigravity activation/deactivation
function M.registerActivationHook(callback)
  if type(callback) == "function" then
    activationHooks[#activationHooks + 1] = callback
  end
end

-- Serialize an Antigravity sync packet into HogwartsP2PCoop's key=value IPC format
function M.serializePacket(payload)
  return string.format(
    "seq=%d\nactor_id=%s\nactor_class=%s\nx=%.1f\ny=%.1f\nz=%.1f\nAntigravity_Active=%s\nduration=%.2f\n",
    tonumber(payload.seq) or 0,
    tostring(payload.actor_id or "unknown"):gsub("[\r\n|]", "_"),
    tostring(payload.actor_class or ""):gsub("[\r\n|]", "_"),
    tonumber(payload.x) or 0.0,
    tonumber(payload.y) or 0.0,
    tonumber(payload.z) or 0.0,
    payload.Antigravity_Active and "True" or "False",
    tonumber(payload.duration) or M.CONFIG.DURATION_SEC
  )
end

-- Parse incoming peer antigravity packets written by p2p_daemon.py to peers.antigravity
-- Expected pipe-delimited line per peer:
--   <pid>|<seq>|<actor_id>|<actor_class>|<x>|<y>|<z>|<True/False>|<duration>
function M.readPeersAntigravity()
  if not (ipc and ipc.readFile) then return nil end
  local text = ipc.readFile("peers.antigravity")
  if not text then return nil end

  local out = {}
  for line in text:gmatch("[^\r\n]+") do
    local cols = {}
    local idx = 1
    for part in (line .. "|"):gmatch("([^|]*)|") do
      cols[idx] = part
      idx = idx + 1
    end
    local pid = tonumber(cols[1])
    local seq = tonumber(cols[2])
    if pid and seq then
      local activeStr = tostring(cols[8] or ""):lower()
      out[pid] = {
        pid                = pid,
        seq                = seq,
        actor_id           = cols[3] or "",
        actor_class        = cols[4] or "",
        x                  = tonumber(cols[5]) or 0.0,
        y                  = tonumber(cols[6]) or 0.0,
        z                  = tonumber(cols[7]) or 0.0,
        Antigravity_Active = (activeStr == "true" or activeStr == "1"),
        duration           = tonumber(cols[9]) or M.CONFIG.DURATION_SEC,
      }
    end
  end
  return out
end

-- Broadcast state change to HogwartsP2PCoop IPC + invoke any custom hooks
local function emitNetworkSync(actor, isActive, duration)
  local loc = getActorLocationSafe(actor) or { X = 0.0, Y = 0.0, Z = 0.0 }
  local cname = ""
  pcall(function() cname = actor:GetClass():GetFName():ToString() end)

  localEventSeq = (localEventSeq % 60000) + 1
  local payload = {
    seq                = localEventSeq,
    actor_id           = buildActorId(actor),
    actor_class        = cname,
    x                  = loc.X,
    y                  = loc.Y,
    z                  = loc.Z,
    Antigravity_Active = (isActive == true),
    duration           = duration or M.CONFIG.DURATION_SEC,
  }

  -- 1. Write atomic IPC packet for p2p_daemon.py to relay over UDP to remote peers
  if ipc and ipc.writeAtomic then
    ipc.writeAtomic("local.antigravity", M.serializePacket(payload))
  end

  -- 2. Notify any Lua-side activation hooks
  for _, cb in ipairs(activationHooks) do
    pcall(cb, payload)
  end

  log(string.format(
    "SYNC OUT #%d: actor_id=%s pos=(%.0f,%.0f,%.0f) Antigravity_Active=%s",
    payload.seq, payload.actor_id, payload.x, payload.y, payload.z,
    tostring(payload.Antigravity_Active)
  ))
end

-- Resolve a remote peer's target actor on this client by Actor ID + World Location
local function findMatchingProxyActor(ev, localPawn)
  local targetLoc = { X = ev.x or 0.0, Y = ev.y or 0.0, Z = ev.z or 0.0 }

  -- 1. Check if the remote peer targeted US (the local player)
  if valid(localPawn) then
    local myLoc = getActorLocationSafe(localPawn)
    if myLoc and dist3D(myLoc, targetLoc) < 150.0 and tostring(ev.actor_id):sub(1, 5) == "peer:" then
      return localPawn
    end
  end

  -- 2. Search world actors matching actor_id / actor_class closest to (x, y, z)
  local searchClasses = {
    "Enemy_Character",
    "Biped_Character",
    "Character",
    "SkeletalMeshActor",
    "StaticMeshActor",
  }
  if ev.actor_class and ev.actor_class ~= "" then
    table.insert(searchClasses, 1, ev.actor_class)
  end

  local bestActor = nil
  local bestDist  = M.CONFIG.REMOTE_MATCH_RADIUS
  local seen      = {}

  for _, className in ipairs(searchClasses) do
    local list = nil
    pcall(function() list = FindAllOf(className) end)
    for _, actor in ipairs(list or {}) do
      local addr = getActorAddress(actor)
      if addr and not seen[addr] then
        seen[addr] = true
        local loc = getActorLocationSafe(actor)
        if loc then
          local d = dist3D(loc, targetLoc)
          -- Exact Actor ID match gets a strong distance bonus
          local idMatch = (ev.actor_id ~= "" and buildActorId(actor) == ev.actor_id)
          local effectiveDist = idMatch and (d * 0.25) or d
          if d <= M.CONFIG.REMOTE_MATCH_RADIUS and effectiveDist < bestDist then
            bestDist  = effectiveDist
            bestActor = actor
          end
        end
      end
    end
  end

  return valid(bestActor) and bestActor or nil
end

-- ----------------------------------------------------------------------------
-- Section 5: Core Activation, Update Loop & Smooth Deactivation
-- ----------------------------------------------------------------------------

-- Activate Antigravity on a target AActor (local or remote-initiated)
function M.activateOnTarget(world, target, durationSec, isRemote)
  if not valid(target) then return false end
  local addr = getActorAddress(target)
  if not addr then return false end

  local dur = tonumber(durationSec) or M.CONFIG.DURATION_SEC
  local now = os.clock()

  -- Cancel any in-progress gravity restoration on this actor
  restoringEffects[addr] = nil

  -- If already floating, simply refresh the timer and re-nudge upward
  local existing = activeEffects[addr]
  if existing and valid(existing.actor) then
    existing.expiresAt = now + dur
    existing.duration  = dur
    if not isRemote then
      emitNetworkSync(target, true, dur)
    end
    log("Refreshed Antigravity timer on " .. buildActorId(target) .. " (" .. tostring(dur) .. "s)")
    return true
  end

  local startLoc = getActorLocationSafe(target) or { X = 0.0, Y = 0.0, Z = 0.0 }
  local startRot = getActorRotationSafe(target)

  local rec = {
    addr             = addr,
    actor            = target,
    actorId          = buildActorId(target),
    isRemote         = (isRemote == true),
    startedAt        = now,
    expiresAt        = now + dur,
    duration         = dur,
    startZ           = startLoc.Z,
    baseRot          = startRot,
    spinYaw          = startRot.Yaw,
    charMove         = nil,
    origGravityScale = M.CONFIG.DEFAULT_GRAVITY_SCALE,
    origMovementMode = 1,
    savedPrimitives  = {},
    vfxComp          = nil,
    lightActor       = nil,
  }

  -- 1. Apply zero gravity & upward impulse/velocity
  applyAntigravityPhysics(rec)

  -- 2. Spawn floating Niagara/Cascade VFX + glowing blue/purple aura light
  rec.vfxComp, rec.lightActor = spawnFloatingVfx(world, target)

  activeEffects[addr] = rec

  -- 3. Sync to remote peers if locally triggered
  if not isRemote then
    emitNetworkSync(target, true, dur)
  end

  log(string.format(
    "Activated Antigravity on %s (duration=%.1fs, remote=%s, charMove=%s, prims=%d)",
    rec.actorId, dur, tostring(rec.isRemote),
    tostring(valid(rec.charMove)), #rec.savedPrimitives
  ))
  return true
end

-- Deactivate Antigravity and smoothly restore gravity scale + physics
function M.deactivateOnAddress(addr, broadcastNetwork)
  local rec = activeEffects[addr]
  if not rec then return end
  activeEffects[addr] = nil

  -- Clean up floating VFX & aura light immediately
  cleanupVfx(rec)

  local target = rec.actor
  if not valid(target) then return end

  -- Re-enable gravity on all saved physical primitive components / ragdoll meshes
  for _, entry in ipairs(rec.savedPrimitives or {}) do
    if valid(entry.comp) then
      setPrimitiveGravitySafe(entry.comp, entry.wasGravityOn ~= false)
    end
  end

  -- Restore upright pitch/roll if we swayed a character
  if valid(rec.charMove) then
    pcall(function()
      local curRot = getActorRotationSafe(target)
      target:K2_SetActorRotation({ Pitch = 0.0, Yaw = curRot.Yaw, Roll = 0.0 }, false)
    end)

    -- Queue smooth gravity scale restoration (0.0 -> 1.0 over RESTORE_BLEND_SEC)
    local targetScale = rec.origGravityScale or M.CONFIG.DEFAULT_GRAVITY_SCALE
    if M.CONFIG.RESTORE_BLEND_SEC > 0.01 then
      restoringEffects[addr] = {
        actor      = target,
        charMove   = rec.charMove,
        fromScale  = M.CONFIG.GRAVITY_SCALE,
        toScale    = targetScale,
        startedAt  = os.clock(),
        blendSec   = M.CONFIG.RESTORE_BLEND_SEC,
      }
    else
      setGravityScaleSafe(rec.charMove, targetScale)
    end
  end

  -- Notify remote peers that Antigravity has ended
  if broadcastNetwork and not rec.isRemote then
    emitNetworkSync(target, false, 0.0)
  end

  log("Deactivated Antigravity on " .. tostring(rec.actorId) .. " (restoring gravity smoothly)")
end

-- Per-tick maintenance (call at ~30 Hz inside ExecuteInGameThread)
function M.tick(dt, world, localPawn)
  local now = os.clock()
  local stepDt = math.max(0.005, math.min(0.1, tonumber(dt) or 0.033))

  -- 1. Process incoming remote peer Antigravity packets
  local remoteMap = M.readPeersAntigravity()
  if remoteMap then
    for pid, ev in pairs(remoteMap) do
      local prevSeq = handledRemoteSeq[pid] or 0
      if ev.seq and ev.seq ~= prevSeq then
        handledRemoteSeq[pid] = ev.seq
        local proxy = findMatchingProxyActor(ev, localPawn)
        if valid(proxy) then
          local proxyAddr = getActorAddress(proxy)
          if ev.Antigravity_Active then
            M.activateOnTarget(world, proxy, ev.duration, true)
          elseif proxyAddr then
            M.deactivateOnAddress(proxyAddr, false)
          end
        else
          log(string.format(
            "SYNC IN #%d from peer %d: no matching actor near (%.0f,%.0f,%.0f) for %s",
            ev.seq, pid, ev.x, ev.y, ev.z, tostring(ev.actor_id)
          ))
        end
      end
    end
  end

  -- 2. Update all active Antigravity targets
  for addr, rec in pairs(activeEffects) do
    if not valid(rec.actor) then
      cleanupVfx(rec)
      activeEffects[addr] = nil
    elseif now >= rec.expiresAt then
      M.deactivateOnAddress(addr, true)
    else
      local target  = rec.actor
      local elapsed = now - rec.startedAt
      local loc     = getActorLocationSafe(target)

      -- Maintain gentle upward drift & weightlessness
      if valid(rec.charMove) then
        setGravityScaleSafe(rec.charMove, M.CONFIG.GRAVITY_SCALE)
        pcall(function()
          local v = rec.charMove.Velocity
          local vx = (v and v.X or 0.0) * M.CONFIG.HORIZONTAL_DAMPING
          local vy = (v and v.Y or 0.0) * M.CONFIG.HORIZONTAL_DAMPING
          local rise = loc and (loc.Z - rec.startZ) or 0.0
          -- Float gently upward until near ceiling, then bob weightlessly
          local targetVz = (rise < M.CONFIG.MAX_RISE_HEIGHT_CM)
            and M.CONFIG.DRIFT_Z_TARGET
            or (math.sin(elapsed * M.CONFIG.SWAY_FREQ_RAD) * 28.0)
          rec.charMove.Velocity = { X = vx, Y = vy, Z = targetVz }
        end)

        -- Gentle spin + weightless sway for floating characters
        rec.spinYaw = (rec.spinYaw + M.CONFIG.SPIN_DEG_PER_SEC * stepDt) % 360.0
        local swayPitch = math.sin(elapsed * M.CONFIG.SWAY_FREQ_RAD) * M.CONFIG.SWAY_AMPLITUDE_DEG
        local swayRoll  = math.cos(elapsed * M.CONFIG.SWAY_FREQ_RAD * 0.8) * M.CONFIG.SWAY_AMPLITUDE_DEG
        pcall(function()
          target:K2_SetActorRotation({ Pitch = swayPitch, Yaw = rec.spinYaw, Roll = swayRoll }, false)
        end)
      elseif #rec.savedPrimitives > 0 then
        -- Keep physical props / ragdolls drifting gently upward & spinning slightly
        for _, entry in ipairs(rec.savedPrimitives) do
          if valid(entry.comp) and entry.wasSimulating then
            setPrimitiveGravitySafe(entry.comp, false)
            pcall(function()
              local rise = loc and (loc.Z - rec.startZ) or 0.0
              local targetVz = (rise < M.CONFIG.MAX_RISE_HEIGHT_CM)
                and M.CONFIG.DRIFT_Z_TARGET
                or (math.sin(elapsed * M.CONFIG.SWAY_FREQ_RAD) * 20.0)
              if entry.comp.SetPhysicsLinearVelocity then
                entry.comp:SetPhysicsLinearVelocity({ X = 0.0, Y = 0.0, Z = targetVz }, false, FName("None"))
              end
            end)
          end
        end
      else
        -- Non-physics proxy actor (e.g., HogwartsP2PCoop remote peer SkeletalMeshActor)
        if loc then
          local rise = math.min(M.CONFIG.MAX_RISE_HEIGHT_CM, elapsed * M.CONFIG.DRIFT_Z_TARGET)
          local bob  = math.sin(elapsed * M.CONFIG.SWAY_FREQ_RAD) * 14.0
          rec.spinYaw = (rec.spinYaw + M.CONFIG.SPIN_DEG_PER_SEC * stepDt) % 360.0
          pcall(function()
            target:K2_SetActorLocationAndRotation(
              { X = loc.X, Y = loc.Y, Z = rec.startZ + rise + bob },
              { Pitch = 0.0, Yaw = rec.spinYaw, Roll = 0.0 },
              false, {}, false
            )
          end)
        end
      end

      -- Keep glowing blue/purple aura light synced to the floating actor with a gentle pulse
      if valid(rec.lightActor) and loc then
        pcall(function()
          rec.lightActor:K2_SetActorLocation({ X = loc.X, Y = loc.Y, Z = loc.Z + 60.0 }, false, {}, false)
          local lc = rec.lightActor.PointLightComponent or rec.lightActor.LightComponent
          if valid(lc) then
            local pulse = 0.8 + 0.2 * math.sin(elapsed * 5.0)
            lc:SetIntensity(M.CONFIG.LIGHT_INTENSITY * pulse)
          end
        end)
      end
    end
  end

  -- 3. Smoothly ramp GravityScale back to 1.0 for recently deactivated characters
  for addr, r in pairs(restoringEffects) do
    if not (valid(r.actor) and valid(r.charMove)) then
      restoringEffects[addr] = nil
    else
      local alpha = math.min(1.0, (now - r.startedAt) / math.max(0.01, r.blendSec))
      local curScale = r.fromScale + (r.toScale - r.fromScale) * alpha
      setGravityScaleSafe(r.charMove, curScale)
      if alpha >= 1.0 then
        restoringEffects[addr] = nil
      end
    end
  end
end

-- Trigger Antigravity from the local player's current aim/target
function M.triggerFromLocalPlayer()
  local pawn, pc = getLocalPlayerAndController()
  if not valid(pawn) then
    log("Trigger skipped: local player pawn not ready")
    return false
  end

  local world = nil
  pcall(function() world = pawn:GetWorld() end)
  if not valid(world) then return false end

  local target = M.findTargetActor(world, pawn, pc)
  if not valid(target) then
    log("No valid target found in crosshair or nearby cone")
    return false
  end

  return M.activateOnTarget(world, target, M.CONFIG.DURATION_SEC, false)
end

-- Clean up all active effects (call on world transition or mod unload)
function M.clearAll()
  for addr, _ in pairs(activeEffects) do
    M.deactivateOnAddress(addr, false)
  end
  activeEffects    = {}
  restoringEffects = {}
  handledRemoteSeq = {}
end

-- ----------------------------------------------------------------------------
-- Section 6: Spell Cast Hooks & Debug Keybind Initialization
-- ----------------------------------------------------------------------------
local function matchesTriggerSpell(name)
  local low = tostring(name or ""):lower()
  for _, pattern in ipairs(M.CONFIG.TRIGGER_SPELLS) do
    if low:find(pattern, 1, true) then return true end
  end
  return false
end

function M.initHooks()
  if hooksRegistered then return end
  hooksRegistered = true

  -- 1. Debug keybind (default F4)
  if RegisterKeyBind and M.CONFIG.DEBUG_KEY then
    pcall(function()
      RegisterKeyBind(M.CONFIG.DEBUG_KEY, function()
        ExecuteInGameThread(function()
          M.triggerFromLocalPlayer()
        end)
      end)
      log("Debug hotkey bound (F4 = Trigger Antigravity)")
    end)
  end

  -- 2. Optional SpellTool cast hook so casting Levioso/Antigravity triggers the effect
  if RegisterHook and #M.CONFIG.TRIGGER_SPELLS > 0 then
    pcall(function()
      RegisterHook("/Script/Phoenix.SpellTool:FireSpell", function(self)
        local st = unwrapParam(self)
        if not valid(st) then return end
        local sname = ""
        pcall(function() sname = st:GetClass():GetFName():ToString() end)
        if matchesTriggerSpell(sname) then
          ExecuteInGameThread(function()
            M.triggerFromLocalPlayer()
          end)
        end
      end)
      log("Hooked /Script/Phoenix.SpellTool:FireSpell for Antigravity triggers")
    end)
  end
end

-- Start an independent 30 Hz LoopAsync if running standalone (not driven by main.lua)
function M.startStandalone()
  if standaloneStarted then return end
  standaloneStarted = true
  M.initHooks()

  local tickBusy = false
  local lastClock = os.clock()
  LoopAsync(M.CONFIG.TICK_INTERVAL_MS, function()
    if tickBusy then return false end
    tickBusy = true
    ExecuteInGameThread(function()
      pcall(function()
        local now = os.clock()
        local dt  = now - lastClock
        lastClock = now
        local pawn = getLocalPlayerAndController()
        if valid(pawn) then
          local world = nil
          pcall(function() world = pawn:GetWorld() end)
          if valid(world) then
            M.tick(dt, world, pawn)
          end
        end
      end)
      tickBusy = false
    end)
    return false
  end)

  log("Antigravity standalone loop started (30 Hz)")
end

return M
