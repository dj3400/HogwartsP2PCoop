-- spell_assets.lua: Runtime resolver & native spawner for ORIGINAL Hogwarts Legacy
-- Niagara (UNiagaraSystem) and Cascade (UParticleSystem) spell visual effects.
-- Never invents fake asset paths or 2D substitutes: inspects the live USpellTool
-- and its Munition CDO via UE4SS reflection to discover the real game assets.
local ipc = require("ipc")
local app = require("appearance")

local M = {}

local function valid(o) return o ~= nil and o:IsValid() end

local assetCache = {}
-- Pre-seeded with real, live-verified Hogwarts Legacy Niagara paths (avoids runtime FindAllOf stalls!)
local spellVfxCache = {
  Stupefy = {
    muzzle = "/Game/VFX/Particles/Magic/Stupify/Niagera/VFX_NS_Stupify_WandTip.VFX_NS_Stupify_WandTip",
    proj   = "/Game/VFX/Particles/Magic/Stupify/Niagera/VFX_NS_Stupify_Projectile.VFX_NS_Stupify_Projectile",
    impact = "/Game/VFX/Particles/Magic/Stupify/Niagera/VFX_NS_Stupify_Impact_Regular.VFX_NS_Stupify_Impact_Regular",
  },
  StupefyHeavy = {
    muzzle = "/Game/VFX/Particles/Magic/Stupify/Niagera/VFX_NE_Stupify_popUp_WandTip.VFX_NE_Stupify_popUp_WandTip",
    proj   = "/Game/VFX/Particles/Magic/Stupify/Niagera/VFX_NS_Stupify_Projectile.VFX_NS_Stupify_Projectile",
    impact = "/Game/VFX/Particles/Magic/Stupify/Niagera/VFX_NS_Stupify_Impact_Regular.VFX_NS_Stupify_Impact_Regular",
  },
  Protego = {
    muzzle = "",
    proj   = "/Game/VFX/Particles/Magic/Protego/VFX_NS_Protego_Avatar_Activate_V3.VFX_NS_Protego_Avatar_Activate_V3",
    impact = "/Game/VFX/Particles/Magic/Protego/VFX_NS_Protego_Avatar_Impact_V3.VFX_NS_Protego_Avatar_Impact_V3",
  },
  Lumos = {
    muzzle = "/Game/VFX/Particles/Magic/Lumos/VFX_NS_Lumos_LensFlare_Muzzle.VFX_NS_Lumos_LensFlare_Muzzle",
    proj   = "",
    impact = "",
  },
  Descendo = {
    muzzle = "",
    proj   = "/Game/VFX/Particles/Magic/Descendo/VFX_NS_Descendo_Proj.VFX_NS_Descendo_Proj",
    impact = "",
  },
}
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

local VFX_EXCLUDE = {
  "/enemies/", "dark_wizard", "goblin", "troll", "spider", "torch", "candle",
  "campfire", "fireplace", "brazier", "fumble", "block", "ambient", "weather",
  "rain", "snow", "fog", "dust", "leaf", "leaves", "water", "splash", "footstep",
  "smoke_env", "lantern", "ui_", "hud_", "cinematic",
}

local function isPlayerSpellVfxPath(pl)
  if not pl or pl == "" then return false end
  for _, bad in ipairs(VFX_EXCLUDE) do
    if pl:find(bad, 1, true) then return false end
  end
  return pl:find("/magic/", 1, true) ~= nil
    or pl:find("/spells/", 1, true) ~= nil
    or pl:find("/wand", 1, true) ~= nil
    or pl:find("stupefy", 1, true) ~= nil
    or pl:find("protego", 1, true) ~= nil
    or pl:find("levioso", 1, true) ~= nil
    or pl:find("incendio", 1, true) ~= nil
    or pl:find("confringo", 1, true) ~= nil
    or pl:find("accio", 1, true) ~= nil
    or pl:find("glacius", 1, true) ~= nil
    or pl:find("diffindo", 1, true) ~= nil
    or pl:find("expelliarmus", 1, true) ~= nil
    or pl:find("avada", 1, true) ~= nil
    or pl:find("crucio", 1, true) ~= nil
    or pl:find("imperio", 1, true) ~= nil
    or pl:find("revelio", 1, true) ~= nil
    or pl:find("lumos", 1, true) ~= nil
end

-- Scan loaded NiagaraSystem / ParticleSystem assets in memory matching a spell keyword
local loadedVfxIndex = nil
local function getLoadedVfxIndex()
  if loadedVfxIndex then return loadedVfxIndex end
  loadedVfxIndex = {}
  for _, clsName in ipairs({ "NiagaraSystem", "ParticleSystem" }) do
    local list = nil
    pcall(function() list = FindAllOf(clsName) end)
    for _, obj in ipairs(list or {}) do
      if valid(obj) then
        local p = app.pathOf(obj)
        if p and p ~= "" and not app.isTransient(p) and not p:find(":", 1, true) then
          local pl = p:lower()
          if isPlayerSpellVfxPath(pl) then
            local prio = (pl:find("/magic/", 1, true) or pl:find("/spells/", 1, true)) and 2 or 1
            loadedVfxIndex[#loadedVfxIndex + 1] = { path = p, low = pl, prio = prio }
          end
        end
      end
    end
  end
  table.sort(loadedVfxIndex, function(a, b) return a.prio > b.prio end)
  ipc.log("SpellAssets indexed " .. tostring(#loadedVfxIndex) .. " player-magic Niagara/Cascade VFX in RAM")
  return loadedVfxIndex
end

local function matchLoadedVfxForSpell(spellName, out)
  local key = tostring(spellName or ""):lower()
  if key == "" then return end
  local tokens = {}
  for _, tok in ipairs({
    "avada", "crucio", "imperio", "incendio", "confringo", "bombarda",
    "diffindo", "expelliarmus", "glacius", "arresto", "levioso", "transform",
    "accio", "flipendo", "depulso", "descendo", "protego", "revelio", "lumos",
    "stupefy", "oppugno", "reparo",
  }) do
    if key:find(tok, 1, true) then
      tokens[#tokens + 1] = tok
    end
  end
  if #tokens == 0 then
    tokens[1] = "stupefy"
    tokens[2] = "basiccast"
  end

  local idx = getLoadedVfxIndex()
  for _, tok in ipairs(tokens) do
    for _, entry in ipairs(idx) do
      if entry.low:find(tok, 1, true) then
        local slot = classifySlot("", entry.path)
        if slot and (not out[slot] or out[slot] == "") then
          out[slot] = entry.path
        elseif not out.proj or out.proj == "" then
          out.proj = entry.path
        end
      end
    end
    if out.proj ~= "" and out.impact ~= "" then break end
  end
end

-- Live-capture the EXACT UNiagaraSystem spawned near the player's wand (runs AT MOST ONCE per unknown spell!)
function M.hasCachedVfx(spellName)
  local entry = spellVfxCache[tostring(spellName or "")]
  return entry ~= nil and ((entry.proj and entry.proj ~= "") or (entry.muzzle and entry.muzzle ~= ""))
end

function M.captureLiveVfxNear(spellName, ox, oy, oz)
  local key = tostring(spellName or "")
  if key == "" or not (ox and oy and oz) then return false end
  if M.hasCachedVfx(key) then return false end
  local keyLow = key:lower()
  local isProtegoSpell = keyLow:find("protego", 1, true) ~= nil
  local captured = false
  local out = spellVfxCache[key] or { muzzle = "", proj = "", impact = "" }

  pcall(function()
    for _, comp in ipairs(FindAllOf("NiagaraComponent") or {}) do
      if valid(comp) then
        local active = false
        pcall(function() active = comp.IsActive and comp:IsActive() == true end)
        if active then
          local loc = nil
          pcall(function() loc = comp:K2_GetComponentLocation() end)
          if loc then
            local dx, dy, dz = loc.X - ox, loc.Y - oy, loc.Z - oz
            local d = math.sqrt(dx * dx + dy * dy + dz * dz)
            if d <= 420.0 then
              local sys = nil
              pcall(function() sys = comp.Asset end)
              if valid(sys) then
                local p = app.pathOf(sys)
                if p and p ~= "" and not app.isTransient(p) and not p:find(":", 1, true) then
                  local pl = p:lower()
                  if isPlayerSpellVfxPath(pl) and (isProtegoSpell or not pl:find("protego", 1, true)) then
                    local slot = classifySlot("", p) or (d < 90.0 and "muzzle" or "proj")
                    if out[slot] == "" then
                      out[slot] = p
                      captured = true
                    end
                  end
                end
              end
            end
          end
        end
      end
    end
  end)

  if captured then
    spellVfxCache[key] = out
    ipc.log(string.format(
      "SpellAssets LIVE CAPTURED [%s]: muzzle=%s | proj=%s | impact=%s",
      key, out.muzzle ~= "" and out.muzzle or "none",
      out.proj ~= "" and out.proj or "none",
      out.impact ~= "" and out.impact or "none"
    ))
  end
  return captured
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
  if out.muzzle == "" or out.proj == "" or out.impact == "" then
    matchLoadedVfxForSpell(key, out)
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
function M.spawnAttached(assetPath, attachComp, socketName, autoDestroy, relLoc)
  if not (valid(attachComp) and assetPath and assetPath ~= "") then return nil end
  ensureEngineRefs()
  local sys = M.loadAsset(assetPath)
  if not valid(sys) then return nil end

  local okVfx, kind = isVfxObject(sys)
  if not okVfx then return nil end

  local sock = FName((socketName and socketName ~= "") and socketName or "None")
  local offLoc = relLoc or { X = 0, Y = 0, Z = 0 }
  local zeroRot = { Pitch = 0, Yaw = 0, Roll = 0 }
  local oneScale = { X = 1, Y = 1, Z = 1 }
  local comp = nil
  if kind == "niagara" and valid(niagaraLib) and niagaraLib.SpawnSystemAttached then
    pcall(function()
      comp = niagaraLib:SpawnSystemAttached(
        sys, attachComp, sock, offLoc, zeroRot, 0,
        autoDestroy ~= false, true, 0, true
      )
    end)
  elseif kind == "cascade" and valid(gameplayStatics) and gameplayStatics.SpawnEmitterAttached then
    pcall(function()
      comp = gameplayStatics:SpawnEmitterAttached(
        sys, attachComp, sock, offLoc, zeroRot, oneScale, 0,
        autoDestroy ~= false, 0, true
      )
    end)
  end
  return valid(comp) and comp or nil
end

-- Safe cleanup: deactivate only (never manually K2_DestroyComponent on pooled Niagara components!)
function M.destroyComponent(comp)
  if not valid(comp) then return end
  pcall(function() if comp.SetAutoDestroy then comp:SetAutoDestroy(true) end end)
  pcall(function() if comp.Deactivate then comp:Deactivate() end end)
end

return M
