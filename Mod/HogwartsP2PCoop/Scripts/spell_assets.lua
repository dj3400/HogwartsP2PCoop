-- spell_assets.lua: Runtime resolver & native spawner for ORIGINAL Hogwarts Legacy
-- Niagara (UNiagaraSystem) and Cascade (UParticleSystem) spell visual effects.
-- Never invents fake asset paths or 2D substitutes: inspects the live USpellTool
-- and its Munition CDO via UE4SS reflection to discover the real game assets.
local ipc = require("ipc")
local app = require("appearance")

local M = {}

local function valid(o) return o ~= nil and o:IsValid() end

local assetCache = {}
local spellVfxCache = {} -- spellName -> { muzzle = path, proj = path, impact = path }
local loggedSpells = {}

local niagaraSysClass = nil
local cascadeSysClass = nil
local niagaraLib = nil
local gameplayStatics = nil
local libsChecked = false

local function ensureEngineRefs()
  if libsChecked then return end
  libsChecked = true
  pcall(function() niagaraSysClass = StaticFindObject("/Script/Niagara.NiagaraSystem") end)
  pcall(function() cascadeSysClass = StaticFindObject("/Script/Engine.ParticleSystem") end)
  pcall(function() niagaraLib = StaticFindObject("/Script/Niagara.Default__NiagaraFunctionLibrary") end)
  pcall(function() gameplayStatics = StaticFindObject("/Script/Engine.Default__GameplayStatics") end)
  ipc.log(string.format(
    "SpellAssets init: NiagaraLib=%s GameplayStatics=%s",
    tostring(valid(niagaraLib)), tostring(valid(gameplayStatics))
  ))
end

local function isVfxObject(obj)
  if not valid(obj) then return false, nil end
  ensureEngineRefs()
  local isN = false
  pcall(function() if valid(niagaraSysClass) and obj:IsA(niagaraSysClass) then isN = true end end)
  if isN then return true, "niagara" end
  local isC = false
  pcall(function() if valid(cascadeSysClass) and obj:IsA(cascadeSysClass) then isC = true end end)
  if isC then return true, "cascade" end
  return false, nil
end

local function classifySlot(propName, assetPath)
  local s = (tostring(propName or "") .. " " .. tostring(assetPath or "")):lower()
  if s:find("impact", 1, true) or s:find("hit", 1, true) or s:find("explo", 1, true)
    or s:find("burst", 1, true) or s:find("fizzle", 1, true) or s:find("aoe", 1, true) then
    return "impact"
  end
  if s:find("muzzle", 1, true) or s:find("prep", 1, true) or s:find("wand", 1, true)
    or s:find("charge", 1, true) or s:find("start", 1, true) then
    return "muzzle"
  end
  if s:find("proj", 1, true) or s:find("trail", 1, true) or s:find("bolt", 1, true)
    or s:find("beam", 1, true) or s:find("loop", 1, true) or s:find("fly", 1, true)
    or s:find("munition", 1, true) or s:find("active", 1, true) or s:find("ribbon", 1, true) then
    return "proj"
  end
  return nil
end

local function scanObjectForVfx(obj, out, depth)
  if not valid(obj) or (depth or 0) > 2 then return end
  local visited = {}
  pcall(function()
    local cls, d = obj:GetClass(), 0
    while valid(cls) and d < 8 do
      cls:ForEachProperty(function(prop)
        local pname = ""
        pcall(function() pname = prop:GetFName():ToString() end)
        if pname == "" or visited[pname] then return end
        visited[pname] = true

        local val = nil
        pcall(function() val = obj[pname] end)
        if not valid(val) then return end

        local okVfx, _ = isVfxObject(val)
        if okVfx then
          local p = app.pathOf(val)
          if p and not app.isTransient(p) and not p:find(":", 1, true) then
            local slot = classifySlot(pname, p)
            if slot and not out[slot] then
              out[slot] = p
            elseif not out.proj then
              out.proj = p
            elseif not out.muzzle then
              out.muzzle = p
            elseif not out.impact then
              out.impact = p
            end
          end
          return
        end

        -- If this property is a Munition UClass, inspect its ClassDefaultObject for projectile/impact VFX!
        local pl = pname:lower()
        if (depth or 0) == 0 and (pl:find("munition", 1, true) or pl:find("projectile", 1, true) or pl:find("actor", 1, true)) then
          local cdo = nil
          pcall(function()
            if val.GetClassDefaultObject then cdo = val:GetClassDefaultObject() end
          end)
          if valid(cdo) then
            scanObjectForVfx(cdo, out, (depth or 0) + 1)
          elseif val.GetClass then
            scanObjectForVfx(val, out, (depth or 0) + 1)
          end
        end
      end)
      cls = cls:GetSuperStruct()
      d = d + 1
    end
  end)
end

-- Resolve & cache the original game Niagara/Cascade asset paths from a live USpellTool
function M.resolveFromSpellTool(spellName, spellToolObj)
  local key = tostring(spellName or "")
  if key ~= "" and spellVfxCache[key] then
    return spellVfxCache[key]
  end
  local out = { muzzle = "", proj = "", impact = "" }
  if valid(spellToolObj) then
    scanObjectForVfx(spellToolObj, out, 0)
  end
  if key ~= "" and (out.muzzle ~= "" or out.proj ~= "" or out.impact ~= "") then
    spellVfxCache[key] = out
    if not loggedSpells[key] then
      loggedSpells[key] = true
      ipc.log(string.format(
        "SpellAssets resolved [%s]: muzzle=%s | proj=%s | impact=%s",
        key, out.muzzle ~= "" and out.muzzle or "none",
        out.proj ~= "" and out.proj or "none",
        out.impact ~= "" and out.impact or "none"
      ))
    end
  end
  return out
end

local assetRegHelpers = nil
local assetRegChecked = false

local function getAssetRegistryHelpers()
  if assetRegChecked then return assetRegHelpers end
  assetRegChecked = true
  pcall(function()
    assetRegHelpers = StaticFindObject("/Script/AssetRegistry.Default__AssetRegistryHelpers")
  end)
  return assetRegHelpers
end

function M.loadAsset(p)
  if not p or p == "" or p == "none" then return nil end
  local o = assetCache[p]
  if o and valid(o) then return o end
  o = nil
  pcall(function() o = StaticFindObject(p) end)
  if valid(o) then assetCache[p] = o; return o end

  local arh = getAssetRegistryHelpers()
  if valid(arh) and arh.GetAsset then
    local fn = nil
    pcall(function()
      if EFindName and EFindName.FNAME_Add then
        fn = FName(p, EFindName.FNAME_Add)
      else
        fn = FName(p)
      end
    end)
    if fn then
      pcall(function() o = arh:GetAsset({ ["ObjectPath"] = fn }) end)
      if valid(o) then assetCache[p] = o; return o end
    end
  end

  if LoadAsset then
    pcall(function() o = LoadAsset(p) end)
    if valid(o) then assetCache[p] = o; return o end
  end
  assetCache[p] = nil
  return nil
end

-- Spawn an original Hogwarts Legacy Niagara or Cascade system at a world transform.
-- Returns the spawned UNiagaraComponent / UParticleSystemComponent, or nil if unavailable.
function M.spawnAtLocation(world, assetPath, loc, rot, scale, autoDestroy)
  if not (valid(world) and assetPath and assetPath ~= "") then return nil end
  ensureEngineRefs()
  local sys = M.loadAsset(assetPath)
  if not valid(sys) then return nil end

  local okVfx, kind = isVfxObject(sys)
  if not okVfx then return nil end

  local sc = { X = scale or 1.0, Y = scale or 1.0, Z = scale or 1.0 }
  local comp = nil
  if kind == "niagara" and valid(niagaraLib) and niagaraLib.SpawnSystemAtLocation then
    pcall(function()
      comp = niagaraLib:SpawnSystemAtLocation(
        world, sys, loc, rot or { Pitch = 0, Yaw = 0, Roll = 0 }, sc,
        autoDestroy ~= false, true, 0, true
      )
    end)
  elseif kind == "cascade" and valid(gameplayStatics) and gameplayStatics.SpawnEmitterAtLocation then
    pcall(function()
      comp = gameplayStatics:SpawnEmitterAtLocation(
        world, sys, loc, rot or { Pitch = 0, Yaw = 0, Roll = 0 }, sc,
        autoDestroy ~= false, 0, true
      )
    end)
  end
  return valid(comp) and comp or nil
end

-- Spawn an original Niagara or Cascade system attached to a character socket (e.g. WandSocket).
function M.spawnAttached(assetPath, attachComp, socketName, autoDestroy)
  if not (valid(attachComp) and assetPath and assetPath ~= "") then return nil end
  ensureEngineRefs()
  local sys = M.loadAsset(assetPath)
  if not valid(sys) then return nil end

  local okVfx, kind = isVfxObject(sys)
  if not okVfx then return nil end

  local sock = FName((socketName and socketName ~= "") and socketName or "None")
  local zeroLoc = { X = 0, Y = 0, Z = 0 }
  local zeroRot = { Pitch = 0, Yaw = 0, Roll = 0 }
  local oneScale = { X = 1, Y = 1, Z = 1 }
  local comp = nil
  if kind == "niagara" and valid(niagaraLib) and niagaraLib.SpawnSystemAttached then
    pcall(function()
      comp = niagaraLib:SpawnSystemAttached(
        sys, attachComp, sock, zeroLoc, zeroRot, 0,
        autoDestroy ~= false, true, 0, true
      )
    end)
  elseif kind == "cascade" and valid(gameplayStatics) and gameplayStatics.SpawnEmitterAttached then
    pcall(function()
      comp = gameplayStatics:SpawnEmitterAttached(
        sys, attachComp, sock, zeroLoc, zeroRot, oneScale, 0,
        autoDestroy ~= false, 0, true
      )
    end)
  end
  return valid(comp) and comp or nil
end

function M.destroyComponent(comp)
  if not valid(comp) then return end
  pcall(function() if comp.Deactivate then comp:Deactivate() end end)
  pcall(function() if comp.K2_DestroyComponent then comp:K2_DestroyComponent(comp) end end)
end

return M
