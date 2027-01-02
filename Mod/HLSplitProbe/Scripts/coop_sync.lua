-- coop_sync.lua (v0.5): Strict hostile-only targeting, verified Phoenix
-- ObjectStateManager/ObjectStateInfo health inspection (NEVER claims damage
-- unless enemy HP actually drops!), accurate SpellTool Lumos detection, and
-- bidirectional 1-4 player P2P combat/revive sync.
local ipc = require("ipc")
local app = require("appearance")
local spellAssets = require("spell_assets")

local M = {}

local function valid(o) return o ~= nil and o:IsValid() end

local castSeq = 0
local dmgOutSeq = 0
local castHooked = false
local castWandAt = nil
local lastCastTime = 0
local toolSet, toolSetPawn, compClass = nil, nil, nil
M.castsSent = 0
M.dmgApplied = 0
M.revivesReceived = 0

local FRIENDLY_EXCLUDE = {
  "student", "fig", "professor", "companion", "vendor", "shop", "merchant",
  "teacher", "houseelf", "deek", "olivander", "sirona", "sebastian", "poppy",
  "natty", "nattai", "amit", "weasley", "black", "hecate", "sharp", "ronen",
  "garlick", "kogawa", "binns", "howin", "shah", "trelawney", "moon", "peeves",
  "nearlyheadless", "civilian", "townsfolk", "villager", "child", "cat", "owl",
  "biped_player", "player", "avatar", "ally", "friendly", "curator", "banker",
  "goblinbanker", "gringotts_banker", "teller", "headmaster", "nurse", "blainey",
  "portrait", "ghost_hogwarts",
}

local HOSTILE_ALLOW = {
  "protector", "guardian", "pensieve", "sentinel", "goblin", "loyalist",
  "poacher", "ashwinder", "darkwizard", "troll", "spider", "acromantula",
  "inferi", "dugbog", "mongrel", "wolf", "ranrok", "rookwood", "harlow",
  "knight", "enemy_", "combat", "raider", "stalker", "executioner", "ranger",
  "duelist", "assassin", "warrior", "acolyte", "animagus", "statue",
}

local function isTrueHostile(ch)
  local cname, fname, fullPath = "", "", ""
  pcall(function() cname = ch:GetClass():GetFName():ToString() end)
  pcall(function() fname = ch:GetFName():ToString() end)
  pcall(function() fullPath = app.pathOf(ch:GetClass()) or "" end)
  local low = (cname .. " " .. fname .. " " .. fullPath):lower()

  for _, bad in ipairs(FRIENDLY_EXCLUDE) do
    if low:find(bad, 1, true) then return false end
  end
  for _, good in ipairs(HOSTILE_ALLOW) do
    if low:find(good, 1, true) then return true end
  end
  local inCombat = false
  pcall(function()
    if ch.bInCombat == true then inCombat = true end
    if ch.IsInCombat and ch:IsInCombat() then inCombat = true end
  end)
  return inCombat
end

-- ===== Verified Phoenix ObjectStateManager / ObjectStateInfo Lookup =====
local osmCache = nil
local osmChecked = false
local function getObjectStateInfo(actor)
  if not valid(actor) then return nil end
  local osi = nil
  pcall(function()
    if not osmChecked then
      osmChecked = true
      osmCache = StaticFindObject("/Script/Phoenix.Default__ObjectStateManager")
        or StaticFindObject("/Script/ObjectStateManager.Default__ObjectStateManager")
        or StaticFindObject("/Script/Phoenix.Default__ObjectStateComponent")
      if valid(osmCache) then
        ipc.log("found Phoenix ObjectStateManager: " .. tostring(app.pathOf(osmCache)))
      end
    end
    if valid(osmCache) and osmCache.GetObjectStateInfo then
      osi = osmCache:GetObjectStateInfo(actor)
    end
  end)
  if valid(osi) then return osi end
  pcall(function()
    if actor.GetObjectStateInfo then osi = actor:GetObjectStateInfo() end
  end)
  if valid(osi) then return osi end
  pcall(function()
    if valid(actor.ObjectStateInfo) then osi = actor.ObjectStateInfo end
  end)
  return valid(osi) and osi or nil
end

local function readEnemyHealth(ch)
  if not valid(ch) then return nil end
  local hp = nil
  local osi = getObjectStateInfo(ch)
  if valid(osi) then
    pcall(function() if osi.GetHealth then hp = tonumber(osi:GetHealth()) end end)
    if hp ~= nil then return hp end
    pcall(function() if osi.Health ~= nil then hp = tonumber(osi.Health) end end)
    if hp ~= nil then return hp end
  end
  pcall(function() if ch.GetHealth then hp = tonumber(ch:GetHealth()) end end)
  return hp
end

-- Inspect exact UFunction names & parameter counts on an actor/ObjectStateInfo (read-only)
local probedActorApi = false
local function probeHealthApiOnce(target)
  if probedActorApi or not valid(target) then return end
  probedActorApi = true
  local function dumpHealthFuncs(label, obj)
    if not valid(obj) then return end
    local found = {}
    pcall(function()
      local c, d = obj:GetClass(), 0
      while valid(c) and d < 8 do
        c:ForEachFunction(function(fn)
          local n = fn:GetFName():ToString()
          local nl = n:lower()
          if nl:find("health", 1, true) or nl:find("damage", 1, true) or nl:find("stateinfo", 1, true) then
            local params = {}
            pcall(function()
              fn:ForEachProperty(function(p)
                params[#params + 1] = p:GetFName():ToString() .. ":" .. p:GetClass():GetFName():ToString()
              end)
            end)
            found[#found + 1] = n .. "(" .. table.concat(params, ",") .. ")"
          end
        end)
        c = c:GetSuperStruct(); d = d + 1
      end
    end)
    if #found > 0 then
      ipc.log("API probe [" .. label .. "]: " .. table.concat(found, " | "):sub(1, 600))
    else
      ipc.log("API probe [" .. label .. "]: none found")
    end
  end
  dumpHealthFuncs(target:GetClass():GetFName():ToString(), target)
  local osi = getObjectStateInfo(target)
  if valid(osi) then
    dumpHealthFuncs("ObjectStateInfo:" .. osi:GetClass():GetFName():ToString(), osi)
  end
end

local function isEnemyAlive(ch)
  local alive = true
  pcall(function()
    if ch.bHidden then alive = false return end
    if ch.IsDead and ch:IsDead() then alive = false return end
    local hp = readEnemyHealth(ch)
    if hp ~= nil and hp <= 0 then alive = false return end
  end)
  return alive
end

local function collectHostileEnemies(myAddr)
  local list = {}
  pcall(function()
    for _, e in ipairs(FindAllOf("Enemy_Character") or {}) do
      if valid(e) then
        local addr = nil
        pcall(function() addr = e:GetAddress() end)
        if addr and addr ~= myAddr and isTrueHostile(e) and isEnemyAlive(e) then
          list[#list + 1] = e
        end
      end
    end
  end)
  return list
end

local lastEnemyScan = 0
local cachedEnemy = nil
local loggedEnemyClasses = {}

function M.scanNearestEnemy(pawn, now)
  if now - lastEnemyScan < 0.5 then
    if cachedEnemy and valid(cachedEnemy.actor) and isEnemyAlive(cachedEnemy.actor) then
      pcall(function()
        local l = cachedEnemy.actor:K2_GetActorLocation()
        if l then cachedEnemy.x, cachedEnemy.y, cachedEnemy.z = l.X, l.Y, l.Z end
      end)
      return cachedEnemy
    end
    cachedEnemy = nil
    return nil
  end
  lastEnemyScan = now
  cachedEnemy = nil
  if not valid(pawn) then return nil end

  local myLoc, myAddr = nil, nil
  pcall(function() myLoc = pawn:K2_GetActorLocation(); myAddr = pawn:GetAddress() end)
  if not myLoc then return nil end

  local best, bestDist = nil, 1800.0
  for _, ch in ipairs(collectHostileEnemies(myAddr)) do
    local l = nil
    pcall(function() l = ch:K2_GetActorLocation() end)
    if l then
      local d = math.sqrt((l.X - myLoc.X) ^ 2 + (l.Y - myLoc.Y) ^ 2 + (l.Z - myLoc.Z) ^ 2)
      if d < bestDist then
        local cname = ""
        pcall(function() cname = ch:GetClass():GetFName():ToString() end)
        bestDist = d
        best = { actor = ch, x = l.X, y = l.Y, z = l.Z, name = cname }
        if cname ~= "" and not loggedEnemyClasses[cname] then
          loggedEnemyClasses[cname] = true
          local hp = readEnemyHealth(ch)
          ipc.log(string.format("hostile enemy locked: %s (dist=%.0f cm, hp=%s)", cname, d, tostring(hp)))
          probeHealthApiOnce(ch)
        end
      end
    end
  end

  cachedEnemy = best
  return best
end

-- Safely inspect parameter count of a UFunction before calling it (prevents crashes!)
local function countInputParams(obj, fnName)
  local count = nil
  pcall(function()
    local c, d = obj:GetClass(), 0
    while valid(c) and d < 8 do
      c:ForEachFunction(function(fn)
        if fn:GetFName():ToString() == fnName then
          local n = 0
          fn:ForEachProperty(function(p)
            local pn = p:GetFName():ToString()
            if pn ~= "ReturnValue" then n = n + 1 end
          end)
          count = n
        end
      end)
      if count ~= nil then return end
      c = c:GetSuperStruct(); d = d + 1
    end
  end)
  return count
end

local appliedDmgSeq = {}
function M.processIncomingDamage(pawn, dmgMap)
  if not (dmgMap and valid(pawn)) then return end
  local myAddr = nil
  pcall(function() myAddr = pawn:GetAddress() end)

  for pid, ev in pairs(dmgMap) do
    if ev.seq and ev.seq ~= (appliedDmgSeq[pid] or 0) then
      appliedDmgSeq[pid] = ev.seq
      local target, bestDist = nil, 550.0
      for _, ch in ipairs(collectHostileEnemies(myAddr)) do
        local l = nil
        pcall(function() l = ch:K2_GetActorLocation() end)
        if l then
          local d = math.sqrt((l.X - ev.x) ^ 2 + (l.Y - ev.y) ^ 2 + (l.Z - ev.z) ^ 2)
          if d < bestDist then bestDist = d; target = ch end
        end
      end

      if valid(target) then
        probeHealthApiOnce(target)
        local hpBefore = readEnemyHealth(target)
        local osi = getObjectStateInfo(target)
        local method = "none"

        -- Only call AdjustHealth/SetHealth safely and verify real HP drop!
        if valid(osi) and osi.AdjustHealth then
          local argc = countInputParams(osi, "AdjustHealth")
          if argc == 1 then
            pcall(function() osi:AdjustHealth(-math.abs(ev.amt)); method = "OSI:AdjustHealth(1)" end)
          elseif argc == 2 then
            pcall(function() osi:AdjustHealth(-math.abs(ev.amt), true); method = "OSI:AdjustHealth(2)" end)
          elseif argc == 3 then
            pcall(function() osi:AdjustHealth(-math.abs(ev.amt), true, true); method = "OSI:AdjustHealth(3)" end)
          end
        elseif valid(osi) and osi.SetHealth and hpBefore ~= nil then
          local nextHp = math.max(0.0, hpBefore - math.abs(ev.amt))
          local ok2 = pcall(function() osi:SetHealth(nextHp, true); method = "OSI:SetHealth(2)" end)
          local hpCheck = readEnemyHealth(target)
          if not (ok2 and hpCheck ~= nil and hpCheck < hpBefore) then
            pcall(function() osi:SetHealth(nextHp); method = "OSI:SetHealth(1)" end)
          end
        end

        local hpAfter = readEnemyHealth(target)
        local verifiedDrop = (hpBefore ~= nil and hpAfter ~= nil and hpAfter < hpBefore)
        if verifiedDrop then
          M.dmgApplied = M.dmgApplied + 1
          local cname = ""
          pcall(function() cname = target:GetClass():GetFName():ToString() end)
          ipc.log(string.format(
            "VERIFIED co-op dmg (%s): peer %d hit %s for %.0f [hp: %.1f -> %.1f]",
            method, pid, cname, ev.amt, hpBefore, hpAfter
          ))
        end
      end
    end
  end
end

local handledReviveSeq = {}
function M.processIncomingRevive(pawn, reviveMap)
  if not (reviveMap and valid(pawn)) then return end
  for pid, seq in pairs(reviveMap) do
    if seq and seq ~= (handledReviveSeq[pid] or 0) then
      handledReviveSeq[pid] = seq
      M.revivesReceived = M.revivesReceived + 1
      local healed = false
      local osi = getObjectStateInfo(pawn)
      if valid(osi) and osi.RestoreHealth then
        pcall(function() osi:RestoreHealth(); healed = true end)
      elseif valid(osi) and osi.SetHealth and osi.GetMaxHealth then
        pcall(function()
          local mx = tonumber(osi:GetMaxHealth())
          if mx and mx > 0 then osi:SetHealth(mx); healed = true end
        end)
      end
      ipc.log(string.format("co-op Rennervate from peer %d (seq=%d, healed=%s)", pid, seq, tostring(healed)))
    end
  end
end

local lumosState = 0
local lastWandObj = nil

local UTILITY_PATTERNS = {
  "revelio", "reparo", "wingardium", "disillusion", "alohomora",
  "conjur", "evanesco", "alter", "nabsack", "brush", "feed", "vivarium",
}

local function kindOfCast(what)
  local l = (what or ""):lower()
  if l:find("protego", 1, true) then return "protego" end
  if l:find("lumos", 1, true) then
    lumosState = (lumosState == 1) and 0 or 1
    return "lumos"
  end
  for _, u in ipairs(UTILITY_PATTERNS) do
    if l:find(u, 1, true) then return "utility" end
  end
  if l:find("heavy", 1, true) then return "heavy" end
  if l:find("basic", 1, true) or l:find("pewpew", 1, true) or l:find("stupefy", 1, true) then
    return "light"
  end
  return "heavy"
end

-- Check real SpellTool:IsLumosActive() on active spell tool (accurate even when cancelled!)
local function checkLumosActive(wand)
  if not valid(wand) then return 0 end
  local realFound = false
  local active = 0
  pcall(function()
    if wand.GetActiveSpellTool then
      local st = wand:GetActiveSpellTool()
      if valid(st) and st.IsLumosActive then
        active = st:IsLumosActive() and 1 or 0
        realFound = true
      end
    end
  end)
  if realFound then
    lumosState = active
    return active
  end
  return lumosState
end

local lastAimTarget = nil

local function readCameraInfo(pc, pawn)
  local cam = { ok = 0, x = 0, y = 0, z = 0, pitch = 0, yaw = 0, roll = 0, fov = 90.0 }
  pcall(function()
    if valid(pc) and valid(pc.PlayerCameraManager) then
      local cm = pc.PlayerCameraManager
      local camLoc = cm:GetCameraLocation()
      local camRot = cm:GetCameraRotation()
      if camLoc and camRot then
        cam.ok = 1
        cam.x, cam.y, cam.z = camLoc.X, camLoc.Y, camLoc.Z
        cam.pitch, cam.yaw, cam.roll = camRot.Pitch or 0, camRot.Yaw or 0, camRot.Roll or 0
        pcall(function()
          if cm.GetFOVAngle then
            local f = tonumber(cm:GetFOVAngle())
            if f and f >= 30 and f <= 150 then cam.fov = f end
          end
        end)
      end
    end
  end)
  if cam.ok == 1 then
    local pitchRad = math.rad(cam.pitch)
    local yawRad = math.rad(cam.yaw)
    local cp = math.cos(pitchRad)
    lastAimTarget = {
      x = cam.x + cp * math.cos(yawRad) * 1800.0,
      y = cam.y + cp * math.sin(yawRad) * 1800.0,
      z = cam.z + math.sin(pitchRad) * 1800.0,
    }
  elseif valid(pawn) then
    pcall(function()
      local l = pawn:K2_GetActorLocation()
      local r = pawn:K2_GetActorRotation()
      if l and r then
        local yawRad = math.rad(r.Yaw or 0)
        lastAimTarget = {
          x = l.X + math.cos(yawRad) * 1500.0,
          y = l.Y + math.sin(yawRad) * 1500.0,
          z = l.Z + 40.0,
        }
      end
    end)
  end
  return cam
end

local function normalizeSpellName(raw)
  local s = tostring(raw or ""):gsub("[^%w_%.]", "_")
  s = s:gsub("^BP_", ""):gsub("SpellTool_C$", ""):gsub("Spell_C$", ""):gsub("_C$", "")
  return s:sub(1, 64)
end

local function spellNameFromObj(obj)
  if not valid(obj) then return "" end
  local name = ""
  pcall(function()
    if obj.DatabaseName then
      local db = obj.DatabaseName:ToString()
      if db and db ~= "" and db ~= "None" then name = db end
    end
  end)
  if name == "" then
    pcall(function() name = obj:GetClass():GetFName():ToString() end)
  end
  if name == "" then
    pcall(function() name = obj:GetFName():ToString() end)
  end
  return normalizeSpellName(name)
end

local lastCastOrigin = nil
local lastCastKey = ""
local lastLocalMontage = ""
local pendingVfxCapture = nil
local function readActiveMontage(pawn)
  if not valid(pawn) then return "", 0.0, 1.0 end
  local mpath, mpos, mrate = "", 0.0, 1.0
  pcall(function()
    local m = pawn.Mesh
    if valid(m) and m.GetAnimInstance then
      local ai = m:GetAnimInstance()
      if valid(ai) and ai.GetCurrentActiveMontage then
        local mtg = ai:GetCurrentActiveMontage()
        if valid(mtg) then
          local p = app.pathOf(mtg)
          if p and p ~= "" and not app.isTransient(p) then
            mpath = p
            if ai.Montage_GetPosition then
              mpos = tonumber(ai:Montage_GetPosition(mtg)) or 0.0
            end
            if ai.Montage_GetPlayRate then
              mrate = tonumber(ai:Montage_GetPlayRate(mtg)) or 1.0
            end
          end
        end
      end
    end
  end)
  return mpath, mpos, mrate
end

local function emitCast(kind, what, spellToolObj)
  local now = os.clock()
  local clean = normalizeSpellName(what)
  if clean == "" then clean = tostring(kind) end
  local key = tostring(kind) .. ":" .. clean
  local minGap = (key == lastCastKey) and 0.18 or 0.05
  if now - lastCastTime < minGap then return end
  lastCastTime = now
  lastCastKey = key
  castSeq = (castSeq % 60000) + 1
  M.castsSent = M.castsSent + 1
  -- Casting an offensive spell automatically cancels Lumos in Hogwarts Legacy
  if kind == "light" or kind == "heavy" or kind == "protego" then
    lumosState = 0
  end

  local vfx = spellAssets.resolveFromSpellTool(clean, spellToolObj)
  local ox, oy, oz = 0, 0, 0
  if lastCastOrigin then
    ox, oy, oz = lastCastOrigin.x, lastCastOrigin.y, lastCastOrigin.z
    -- Only do a single-shot live capture for unknown spells that aren't already cached (zero FPS impact!)
    if not spellAssets.hasCachedVfx(clean) then
      pendingVfxCapture = { spell = clean, ox = ox, oy = oy, oz = oz, deadline = now + 0.12 }
    end
  end

  local tx, ty, tz = 0, 0, 0
  if cachedEnemy and (kind == "light" or kind == "heavy") then
    tx, ty, tz = cachedEnemy.x, cachedEnemy.y, cachedEnemy.z
    dmgOutSeq = (dmgOutSeq % 60000) + 1
    local amt = (kind == "heavy") and 35.0 or 18.0
    ipc.writeAtomic(
      "local.dmg",
      string.format("seq=%d\nx=%.1f\ny=%.1f\nz=%.1f\namt=%.1f\nspell=%s\n", dmgOutSeq, tx, ty, tz, amt, clean)
    )
  elseif (kind == "light" or kind == "heavy") and lastAimTarget then
    tx, ty, tz = lastAimTarget.x, lastAimTarget.y, lastAimTarget.z
  end
  ipc.writeAtomic(
    "local.cast",
    string.format(
      "seq=%d\nkind=%s\nspell=%s\nox=%.1f\noy=%.1f\noz=%.1f\ntx=%.1f\nty=%.1f\ntz=%.1f\nmuzzle_fx=%s\nproj_fx=%s\nimpact_fx=%s\nanim_montage=%s\n",
      castSeq, kind, clean, ox, oy, oz, tx, ty, tz,
      vfx.muzzle or "", vfx.proj or "", vfx.impact or "", lastLocalMontage or ""
    )
  )
  if M.castsSent <= 60 then
    ipc.log("cast sent #" .. castSeq .. ": " .. kind .. " (" .. clean .. ")")
  end
end

function M.emitProtego()
  if valid(lastWandObj) then
    emitCast("protego", "Protego", nil)
  end
end

local function getActorCompClass()
  if not valid(compClass) then compClass = StaticFindObject("/Script/Engine.ActorComponent") end
  return compClass
end

function M.ensureWandHooks(pawn)
  if not valid(pawn) then return end
  local pawnAt = nil
  pcall(function() pawnAt = pawn:GetAddress() end)
  if not (valid(toolSet) and toolSetPawn == pawnAt) then
    toolSet, toolSetPawn = nil, pawnAt
    pcall(function()
      local cc = getActorCompClass()
      for _, c in ipairs(pawn:K2_GetComponentsByClass(cc) or {}) do
        local o = c
        pcall(function() o = c:get() end)
        if valid(o) and o:GetFName():ToString() == "ToolSetComponent" then
          toolSet = o
          break
        end
      end
    end)
  end

  local wand = nil
  if valid(toolSet) then pcall(function() wand = toolSet:GetActiveTool() end) end
  if not valid(wand) then return end
  lastWandObj = wand
  pcall(function() castWandAt = wand:GetAddress() end)
  if castHooked then return end

  local path = nil
  pcall(function()
    local c, d = wand:GetClass(), 0
    while valid(c) and d < 8 do
      if c:GetFName():ToString() == "WandTool" then path = app.pathOf(c); break end
      c = c:GetSuperStruct(); d = d + 1
    end
  end)
  if not path then return end
  castHooked = true

  local targets = {
    { path .. ":OnSpellCasted", "cast" },
    { path .. ":CastActiveSpell", "cast" },
    { path .. ":ActivateSpell", "cast" },
    { path .. ":OnSpell_Pressed", "press" },
    { path .. ":OnProtego_Pressed", "protego" },
    { path .. ":CastProtego", "protego" },
    { path .. ":ProtegoStart", "protego" },
  }
  for _, entry in ipairs(targets) do
    local target, role = entry[1], entry[2]
    local ok = pcall(function()
      RegisterHook(target, function(self, a1)
        local me = nil
        pcall(function() me = self:get():GetAddress() end)
        if not me or me ~= castWandAt then return end
        if role == "protego" then emitCast("protego", "Protego", nil); return end
        local what = ""
        local stObj = nil
        pcall(function()
          local v = a1 and a1:get()
          if type(v) == "userdata" then
            stObj = v
            what = spellNameFromObj(v)
          elseif type(v) == "string" then
            what = normalizeSpellName(v)
          end
        end)
        if what == "" or what == "None" or what == "false" or what == "true" or what:match("^%d+$") then
          what = ""
          pcall(function()
            local st = self:get():GetActiveSpellTool()
            if valid(st) then
              stObj = st
              what = spellNameFromObj(st)
            end
          end)
        end
        if what ~= "" and not what:match("^%d+$") then
          emitCast(kindOfCast(what), what, stObj)
        end
      end)
    end)
    if ok then ipc.log("wand hook " .. target .. ": ok") end
  end

  -- Also hook USpellTool base methods so slotted diamond spells (Incendio, Accio, Levioso, Confringo, Protego, etc.) ALWAYS fire with exact names!
  local spellToolBase = "/Script/Phoenix.SpellTool"
  for _, fn in ipairs({ "FireSpell", "StartSpell", "ActivateSpell", "Prep", "CastSpell", "OnCastSpell" }) do
    local target = spellToolBase .. ":" .. fn
    local ok = pcall(function()
      RegisterHook(target, function(self)
        local st = nil
        pcall(function() st = self:get() end)
        if not valid(st) then return end
        local isLocal = false
        pcall(function()
          local owner = st.GetOwner and st:GetOwner() or nil
          if valid(owner) and owner:GetAddress() == toolSetPawn then isLocal = true end
        end)
        if not isLocal then
          pcall(function()
            local wt = st.WandTool or (st.GetWandTool and st:GetWandTool())
            if valid(wt) and wt:GetAddress() == castWandAt then isLocal = true end
          end)
        end
        if not isLocal then return end
        local sname = spellNameFromObj(st)
        if sname ~= "" and sname ~= "SpellTool" then
          emitCast(kindOfCast(sname), sname, st)
        end
      end)
    end)
    if ok then ipc.log("spelltool hook " .. target .. ": ok") end
  end
end

local lastLocalHp = nil
local seenMaxHp = 100.0
local localHitSeq = 0
local missionMgrCache = nil
local schedulerCache = nil
local lastQuestScan = 0
local cachedQuest = ""
local cachedWorldHour = -1.0
local lastSyncedHostQuest = ""
local lastWorldClockSync = 0
local lastEnemyExport = 0
local lastAggroSync = 0

local function readQuestAndWorldHour(now)
  if now - lastQuestScan < 2.0 then
    return cachedQuest, cachedWorldHour
  end
  lastQuestScan = now

  -- 1. Read tracked quest from MissionManager (safe pcall, never mutates saves)
  pcall(function()
    if not valid(missionMgrCache) then
      missionMgrCache = FindFirstOf("MissionManager") or StaticFindObject("/Script/Phoenix.Default__MissionManager")
    end
    if valid(missionMgrCache) then
      local q = nil
      if missionMgrCache.GetTrackedMissionID then
        q = missionMgrCache:GetTrackedMissionID()
      elseif missionMgrCache.GetActiveMissionName then
        q = missionMgrCache:GetActiveMissionName()
      elseif missionMgrCache.TrackedMissionID then
        q = missionMgrCache.TrackedMissionID
      end
      if q ~= nil then
        local qs = (type(q) == "userdata" and q.ToString) and q:ToString() or tostring(q)
        if qs and qs ~= "" and qs ~= "None" and qs ~= "nil" then
          cachedQuest = qs:gsub("[\r\n|]", "_"):sub(1, 64)
        end
      end
    end
  end)

  -- 2. Read world time-of-day hour (0..24) from Scheduler
  pcall(function()
    if not valid(schedulerCache) then
      schedulerCache = FindFirstOf("Scheduler") or StaticFindObject("/Script/DayNight.Default__Scheduler")
    end
    if valid(schedulerCache) then
      local h = nil
      if schedulerCache.GetHourOfTheDay then
        h = tonumber(schedulerCache:GetHourOfTheDay())
      elseif schedulerCache.GetTimeOfDay then
        h = tonumber(schedulerCache:GetTimeOfDay())
      end
      if h and h >= 0.0 and h <= 24.0 then
        cachedWorldHour = h
      end
    end
  end)

  return cachedQuest, cachedWorldHour
end

-- Sync Guest's tracked quest & world time-of-day to Host's world state
function M.syncWorldAndQuestFromPeers(peerList, myRole, now)
  if not peerList or myRole == "host" then return end
  local hostPeer = nil
  for _, p in ipairs(peerList) do
    if p.pid == 0 and p.in_world == 1 then hostPeer = p; break end
  end
  if not hostPeer then return end

  -- 1. Quest tracking sync
  local hq = hostPeer.quest or ""
  if hq ~= "" and hq ~= lastSyncedHostQuest then
    lastSyncedHostQuest = hq
    local tracked = false
    pcall(function()
      if not valid(missionMgrCache) then
        missionMgrCache = FindFirstOf("MissionManager") or StaticFindObject("/Script/Phoenix.Default__MissionManager")
      end
      if valid(missionMgrCache) then
        if missionMgrCache.TrackMission then
          missionMgrCache:TrackMission(FName(hq))
          tracked = true
        elseif missionMgrCache.SetTrackedMission then
          missionMgrCache:SetTrackedMission(FName(hq))
          tracked = true
        end
      end
    end)
    ipc.log("Quest sync from Host: '" .. hq .. "' (tracked=" .. tostring(tracked) .. ")")
  end

  -- 2. World time-of-day sync (throttled to every 15s, only if > 0.75h drift)
  local hh = tonumber(hostPeer.world_hour) or -1.0
  if hh >= 0.0 and hh <= 24.0 and (now - lastWorldClockSync) >= 15.0 then
    if cachedWorldHour < 0.0 or math.abs(hh - cachedWorldHour) > 0.75 then
      lastWorldClockSync = now
      pcall(function()
        if not valid(schedulerCache) then
          schedulerCache = FindFirstOf("Scheduler") or StaticFindObject("/Script/DayNight.Default__Scheduler")
        end
        if valid(schedulerCache) then
          if schedulerCache.AdvanceTimeToHour then
            schedulerCache:AdvanceTimeToHour(hh)
          elseif schedulerCache.SetTimeOfDay then
            schedulerCache:SetTimeOfDay(hh)
          end
        end
      end)
    end
  end
end

-- Host exports up to 8 nearest hostile enemies (~5 Hz) for synchronized co-op world combat
function M.exportNearbyEnemies(pawn, now)
  if not valid(pawn) or (now - lastEnemyExport) < 0.22 then return end
  lastEnemyExport = now
  local myLoc, myAddr = nil, nil
  pcall(function() myLoc = pawn:K2_GetActorLocation(); myAddr = pawn:GetAddress() end)
  if not myLoc then return end

  local scored = {}
  pcall(function()
    for _, ch in ipairs(FindAllOf("Enemy_Character") or {}) do
      if valid(ch) then
        local addr = nil
        pcall(function() addr = ch:GetAddress() end)
        if addr and addr ~= myAddr and isTrueHostile(ch) then
          local l = nil
          pcall(function() l = ch:K2_GetActorLocation() end)
          if l then
            local d = math.sqrt((l.X - myLoc.X) ^ 2 + (l.Y - myLoc.Y) ^ 2 + (l.Z - myLoc.Z) ^ 2)
            if d <= 2800.0 then
              local hp = readEnemyHealth(ch) or 0.0
              local alive = isEnemyAlive(ch) and 1 or 0
              local rag = 0
              pcall(function()
                if valid(ch.Mesh) and ch.Mesh.IsSimulatingPhysics and ch.Mesh:IsSimulatingPhysics() then rag = 1 end
              end)
              local yaw = 0.0
              pcall(function() yaw = ch:K2_GetActorRotation().Yaw or 0.0 end)
              local eid = ""
              pcall(function() eid = ch:GetClass():GetFName():ToString() end)
              scored[#scored + 1] = { d = d, eid = eid, x = l.X, y = l.Y, z = l.Z, yaw = yaw, hp = hp, alive = alive, rag = rag }
            end
          end
        end
      end
    end
  end)

  if #scored == 0 then return end
  table.sort(scored, function(a, b) return a.d < b.d end)
  local lines = {}
  for i = 1, math.min(8, #scored) do
    local e = scored[i]
    lines[#lines + 1] = string.format(
      "%s|%.1f|%.1f|%.1f|%.1f|%.1f|%d|%d",
      e.eid:gsub("|", "_"), e.x, e.y, e.z, e.yaw, e.hp, e.alive, e.rag
    )
  end
  ipc.writeAtomic("local.enemies", table.concat(lines, "\n") .. "\n")
end

-- Guest applies synced Host enemy HP, ragdoll/death, and gentle position reconciliation
function M.applyIncomingEnemies(pawn, enemyList)
  if not (enemyList and #enemyList > 0 and valid(pawn)) then return end
  local myAddr = nil
  pcall(function() myAddr = pawn:GetAddress() end)
  local localEnemies = collectHostileEnemies(myAddr)
  if #localEnemies == 0 then return end

  for _, en in ipairs(enemyList) do
    local best, bestDist = nil, 650.0
    for _, ch in ipairs(localEnemies) do
      local l = nil
      pcall(function() l = ch:K2_GetActorLocation() end)
      if l then
        local d = math.sqrt((l.X - en.x) ^ 2 + (l.Y - en.y) ^ 2 + (l.Z - en.z) ^ 2)
        if d < bestDist then bestDist = d; best = ch end
      end
    end
    if valid(best) then
      local osi = getObjectStateInfo(best)
      local localHp = readEnemyHealth(best)
      -- Sync lower HP or death from Host
      if valid(osi) and osi.SetHealth and localHp ~= nil then
        local targetHp = (en.alive == 0) and 0.0 or en.hp
        if targetHp < localHp - 1.0 then
          pcall(function() osi:SetHealth(targetHp, true) end)
        end
      end
      -- Sync enemy ragdoll if dead/ragdolled on Host
      if (en.ragdoll == 1 or en.alive == 0) and valid(best.Mesh) then
        pcall(function()
          if best.Mesh.SetSimulatePhysics and not best.Mesh:IsSimulatingPhysics() then
            best.Mesh:SetSimulatePhysics(true)
          end
        end)
      elseif bestDist > 260.0 and bestDist < 650.0 then
        -- Gentle position reconciliation if drifted far from Host
        pcall(function()
          local cur = best:K2_GetActorLocation()
          if cur then
            best:K2_SetActorLocation({
              X = cur.X + (en.x - cur.X) * 0.25,
              Y = cur.Y + (en.y - cur.Y) * 0.25,
              Z = cur.Z + (en.z - cur.Z) * 0.25,
            }, false, {}, false)
          end
        end)
      end
    end
  end
end

-- Direct nearby hostile enemies to aggro & focus on whichever player (local, Ghost, or remote peer) is closest!
function M.syncEnemyAggro(pawn, peerActors, now)
  if not (valid(pawn) and peerActors and #peerActors > 0) then return end
  if (now - lastAggroSync) < 1.2 then return end
  lastAggroSync = now

  local myLoc, myAddr = nil, nil
  pcall(function() myLoc = pawn:K2_GetActorLocation(); myAddr = pawn:GetAddress() end)
  if not myLoc then return end

  for _, ch in ipairs(collectHostileEnemies(myAddr)) do
    local eloc = nil
    pcall(function() eloc = ch:K2_GetActorLocation() end)
    if eloc then
      local dMe = math.sqrt((eloc.X - myLoc.X) ^ 2 + (eloc.Y - myLoc.Y) ^ 2 + (eloc.Z - myLoc.Z) ^ 2)
      if dMe <= 2400.0 then
        local closestPeer, closestDist = nil, dMe
        for _, pa in ipairs(peerActors) do
          if valid(pa) then
            local pl = nil
            pcall(function() pl = pa:K2_GetActorLocation() end)
            if pl then
              local dp = math.sqrt((eloc.X - pl.X) ^ 2 + (eloc.Y - pl.Y) ^ 2 + (eloc.Z - pl.Z) ^ 2)
              if dp < closestDist then
                closestDist = dp
                closestPeer = pa
              end
            end
          end
        end

        if valid(closestPeer) then
          pcall(function()
            local ctrl = (ch.GetController and ch:GetController()) or ch.Controller
            if valid(ctrl) then
              if ctrl.K2_SetFocus then ctrl:K2_SetFocus(closestPeer)
              elseif ctrl.SetFocus then ctrl:SetFocus(closestPeer) end
            end
          end)
          pcall(function()
            if ch.SetCombatTarget then ch:SetCombatTarget(closestPeer) end
          end)
        end
      end
    end
  end
end

function M.readLocalState(pawn, now, pc)
  local s = {
    x = 0, y = 0, z = 0,
    pitch = 0, yaw = 0, roll = 0,
    speed = 0, vx = 0, vy = 0, vz = 0,
    mode = 1, flying = 0, crouching = 0, lumos = 0,
    hp = 100, max_hp = 100, alive = 1,
    injured = 0, ragdoll = 0, hit_seq = localHitSeq,
    in_world = 0,
    level = "", quest = "", world_hour = -1.0,
    anim_montage = "", anim_pos = 0.0, anim_rate = 1.0,
    enemy_ok = 0, enemy_x = 0, enemy_y = 0, enemy_z = 0,
    cam_ok = 0, cam_x = 0, cam_y = 0, cam_z = 0, cam_pitch = 0, cam_yaw = 0, cam_roll = 0, cam_fov = 90.0,
  }
  if not valid(pawn) then return s end

  local gotMeshTransform = false
  pcall(function()
    local m = pawn.Mesh
    if valid(m) then
      local loc = m:K2_GetComponentLocation()
      local rot = m:K2_GetComponentRotation()
      if loc and rot then
        s.x, s.y, s.z = loc.X, loc.Y, loc.Z
        s.pitch, s.yaw, s.roll = rot.Pitch, rot.Yaw, rot.Roll
        gotMeshTransform = true
      end
    end
  end)

  if not gotMeshTransform then
    pcall(function()
      local loc = pawn:K2_GetActorLocation()
      local rot = pawn:K2_GetActorRotation()
      if loc and rot then
        s.x, s.y, s.z = loc.X, loc.Y, loc.Z - 88.0
        s.pitch, s.yaw, s.roll = rot.Pitch, (rot.Yaw - 90.0) % 360.0, rot.Roll
      end
    end)
  end

  pcall(function()
    local cm = pawn.CharacterMovement
    if valid(cm) then
      local v = cm.Velocity
      if v then
        s.vx = v.X or 0
        s.vy = v.Y or 0
        s.speed = math.sqrt(s.vx * s.vx + s.vy * s.vy)
        s.vz = v.Z or 0
      end
      s.mode = tonumber(cm.MovementMode) or 1
      if s.mode == 5 or s.speed > 900 then s.flying = 1 end
      if cm.IsCrouching and cm:IsCrouching() then s.crouching = 1 end
    end
  end)
  pcall(function()
    if pawn.bIsCrouched == true then s.crouching = 1 end
  end)

  local mpath, mpos, mrate = readActiveMontage(pawn)
  s.anim_montage = mpath
  s.anim_pos = mpos
  s.anim_rate = mrate
  lastLocalMontage = mpath

  if pendingVfxCapture then
    local clk = now or os.clock()
    if clk <= pendingVfxCapture.deadline then
      if spellAssets.captureLiveVfxNear(pendingVfxCapture.spell, pendingVfxCapture.ox, pendingVfxCapture.oy, pendingVfxCapture.oz) then
        pendingVfxCapture = nil
      end
    else
      pendingVfxCapture = nil
    end
  end

  s.lumos = checkLumosActive(lastWandObj)

  local myHp = readEnemyHealth(pawn)
  if myHp ~= nil then
    s.hp = myHp
    if myHp > seenMaxHp then seenMaxHp = myHp end
    pcall(function()
      local osi = getObjectStateInfo(pawn)
      if valid(osi) and osi.GetMaxHealth then
        local mx = tonumber(osi:GetMaxHealth())
        if mx and mx > 0 then seenMaxHp = mx end
      end
    end)
    if lastLocalHp ~= nil and (lastLocalHp - myHp) >= 2.0 then
      localHitSeq = (localHitSeq % 60000) + 1
    end
    lastLocalHp = myHp
  end
  s.max_hp = seenMaxHp
  s.hit_seq = localHitSeq

  pcall(function()
    if pawn.IsDead then s.alive = pawn:IsDead() and 0 or 1 end
  end)
  if s.hp <= 0 then s.alive = 0 end
  if s.max_hp > 0 and (s.hp / s.max_hp) < 0.35 then s.injured = 1 end

  pcall(function()
    local m = pawn.Mesh
    if valid(m) and m.IsSimulatingPhysics and m:IsSimulatingPhysics() then
      s.ragdoll = 1
    end
  end)
  if s.alive == 0 then s.ragdoll = 1 end

  local qId, wHour = readQuestAndWorldHour(now or os.clock())
  s.quest = qId
  s.world_hour = wHour

  pcall(function()
    local w = pawn:GetWorld()
    if valid(w) then s.level = w:GetFName():ToString() end
  end)

  local enemy = M.scanNearestEnemy(pawn, now or os.clock())
  if enemy then
    s.enemy_ok = 1
    s.enemy_x, s.enemy_y, s.enemy_z = enemy.x, enemy.y, enemy.z
  end

  local cam = readCameraInfo(pc, pawn)
  s.cam_ok = cam.ok
  s.cam_x, s.cam_y, s.cam_z = cam.x, cam.y, cam.z
  s.cam_pitch, s.cam_yaw, s.cam_roll, s.cam_fov = cam.pitch, cam.yaw, cam.roll, cam.fov

  -- Track real wand socket origin for replicated spell projectiles
  local gotWandOrigin = false
  pcall(function()
    local m = pawn.Mesh
    if valid(m) and m.GetSocketLocation then
      local sl = m:GetSocketLocation(FName("WandSocket"))
      if sl and (math.abs(sl.X) + math.abs(sl.Y)) > 10.0 then
        lastCastOrigin = { x = sl.X, y = sl.Y, z = sl.Z }
        gotWandOrigin = true
      end
    end
  end)
  if not gotWandOrigin and (math.abs(s.x) + math.abs(s.y)) > 10.0 then
    local fwd = math.rad((s.yaw or 0) + 90.0)
    lastCastOrigin = { x = s.x + math.cos(fwd) * 55.0, y = s.y + math.sin(fwd) * 55.0, z = s.z + 128.0 }
  end

  s.in_world = 1
  return s
end

function M.writeLocalState(s)
  ipc.writeAtomic(
    "local.state",
    string.format(
      "x=%.1f\ny=%.1f\nz=%.1f\npitch=%.1f\nyaw=%.1f\nroll=%.1f\n"
        .. "speed=%.1f\nvx=%.1f\nvy=%.1f\nvz=%.1f\nmode=%d\nflying=%d\ncrouching=%d\nlumos=%d\n"
        .. "hp=%.1f\nmax_hp=%.1f\nalive=%d\ninjured=%d\nragdoll=%d\nhit_seq=%d\n"
        .. "in_world=%d\nlevel=%s\nquest=%s\nworld_hour=%.2f\nanim_montage=%s\nanim_pos=%.2f\nanim_rate=%.2f\n"
        .. "enemy_ok=%d\nenemy_x=%.1f\nenemy_y=%.1f\nenemy_z=%.1f\n"
        .. "cam_ok=%d\ncam_x=%.1f\ncam_y=%.1f\ncam_z=%.1f\ncam_pitch=%.2f\ncam_yaw=%.2f\ncam_roll=%.2f\ncam_fov=%.1f\n",
      s.x, s.y, s.z, s.pitch, s.yaw, s.roll,
      s.speed, s.vx or 0, s.vy or 0, s.vz, s.mode, s.flying, s.crouching or 0, s.lumos,
      s.hp, s.max_hp or 100, s.alive, s.injured or 0, s.ragdoll or 0, s.hit_seq or 0,
      s.in_world, s.level, s.quest, s.world_hour or -1.0, s.anim_montage or "", s.anim_pos or 0, s.anim_rate or 1,
      s.enemy_ok, s.enemy_x, s.enemy_y, s.enemy_z,
      s.cam_ok or 0, s.cam_x or 0, s.cam_y or 0, s.cam_z or 0,
      s.cam_pitch or 0, s.cam_yaw or 0, s.cam_roll or 0, s.cam_fov or 90.0
    )
  )
end

return M
