-- appearance_replication.lua: Dedicated CharacterAppearanceReplicationManager.
-- Manages reliable remote character model resolution, LoadAsset disk loading,
-- material/texture instance application, clothing/hair/wand attachment, and
-- live appearance updates for both Host and Guest players.
local ipc = require("ipc")
local app = require("appearance")

local M = {}

local function valid(o) return o ~= nil and o:IsValid() end

local SMA_PATH = "/Script/Engine.SkeletalMeshActor"
local WAND_SOCKET_CANDIDATES = {
  "RightHandAttach", "SKT_RightHand", "WandSocket", "Wand_Socket",
  "RightHandSocket", "Weapon_R", "RightHand", "hand_r", "Hand_R",
  "RightHandMiddle1", "b_RightHand", "R_Hand",
}

local assetCache = {}
local failedCache = {}
local smaClassCache = nil
local assetRegHelpers = nil
local assetRegChecked = false

local function getAssetRegistryHelpers()
  if assetRegChecked then return assetRegHelpers end
  assetRegChecked = true
  pcall(function()
    assetRegHelpers = StaticFindObject("/Script/AssetRegistry.Default__AssetRegistryHelpers")
  end)
  ipc.log("AppearanceReplication AssetRegistryHelpers=" .. tostring(valid(assetRegHelpers)))
  return assetRegHelpers
end

local function findOrAddFName(name)
  local fn = nil
  pcall(function()
    if EFindName and EFindName.FNAME_Add then
      fn = FName(name, EFindName.FNAME_Add)
    else
      fn = FName(name)
    end
  end)
  return fn
end

function M.getSmaClass()
  if valid(smaClassCache) then return smaClassCache end
  smaClassCache = StaticFindObject(SMA_PATH)
  return smaClassCache
end

function M.loadAsset(p)
  if not p or p == "" or p == "none" then return nil end
  local o = assetCache[p]
  if o and valid(o) then return o end
  if failedCache[p] then return nil end
  o = nil
  pcall(function() o = StaticFindObject(p) end)
  if valid(o) then assetCache[p] = o; return o end

  -- UE4SS 3.0.1 official disk asset loader (same method used by BPModLoaderMod on UE 4.27!)
  local arh = getAssetRegistryHelpers()
  if valid(arh) and arh.GetAsset then
    local fn = findOrAddFName(p)
    if fn then
      pcall(function()
        o = arh:GetAsset({ ["ObjectPath"] = fn })
      end)
      if valid(o) then assetCache[p] = o; return o end
    end
  end

  -- Fallback for newer UE4SS builds that expose global LoadAsset
  if LoadAsset then
    pcall(function() o = LoadAsset(p) end)
    if valid(o) then assetCache[p] = o; return o end
  end

  failedCache[p] = true
  return nil
end

local function showComp(comp)
  pcall(function() comp:SetVisibility(true, false) end)
  pcall(function() comp:SetHiddenInGame(false, false) end)
  pcall(function() comp:SetRenderCustomDepth(false) end)
  pcall(function() comp.VisibilityBasedAnimTickOption = 0 end)
end

local function applyParams(comp, k, base, pre, look, stats)
  local same = look[pre .. ".same"]
  if same then pre = pre:gsub("%d+$", same) end
  if not (look[pre .. ".v.1"] or look[pre .. ".s.1"] or look[pre .. ".t.1"]) then return false end
  local mid = nil
  pcall(function() mid = comp:CreateDynamicMaterialInstance(k, base, FName("None")) end)
  if not valid(mid) then return false end

  local function each(kind, f)
    for i = 1, 512 do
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
    if v then
      pcall(function() mid:SetScalarParameterValue(FName(n), v) end)
    end
  end)

  each("t", function(n, p)
    local tex = M.loadAsset(p)
    if tex then
      pcall(function() mid:SetTextureParameterValue(FName(n), tex) end)
      if stats then stats.textures = stats.textures + 1 end
    end
  end)

  if stats then stats.dmi = stats.dmi + 1 end
  return true
end

local function setMaterials(comp, prefix, look, stats)
  for k = 0, 15 do
    local id = look[prefix .. k]
    if id and not id:find(":", 1, true) and not id:find("MaterialInstanceDynamic", 1, true) then
      local m = M.loadAsset(id)
      if m then
        pcall(function() comp:SetMaterial(k, m) end)
        pcall(applyParams, comp, k, m, prefix .. k, look, stats)
      end
    end
  end
end

local function spawnPiece(world, smaClass, spawnLoc, spawnRot, mesh, socket, look, matPrefix, leader, stats)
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
    pcall(function() c:SetBoundsScale(2.0) end)
  end
  setMaterials(c, matPrefix, look, stats)
  showComp(c)
  pcall(function() a:SetActorHiddenInGame(false) end)
  return a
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

local function spawnWandPiece(world, smaClass, spawnLoc, spawnRot, wandMesh, look, leader, stats)
  local a = world:SpawnActor(smaClass, spawnLoc, spawnRot)
  if not valid(a) then return nil, nil, false end
  pcall(function() a:SetActorEnableCollision(false) end)
  local c = a.SkeletalMeshComponent
  if not valid(c) then return nil, nil, false end
  c:SetSkeletalMesh(wandMesh, false)
  setMaterials(c, "wand.mat.", look, stats)
  showComp(c)
  pcall(function() a:SetActorHiddenInGame(false) end)

  -- Never call SetMasterPoseComponent on a wand (different skeleton collapses it to invisible!)
  local sock = findWandSocket(leader, look["wand.socket"])
  if sock then
    pcall(function() c:K2_AttachToComponent(leader, FName(sock), 2, 2, 2, false) end)
    return a, sock, false
  end
  return a, nil, true
end

function M.isActorShown(a)
  local ok = false
  pcall(function()
    local c = a.SkeletalMeshComponent
    ok = valid(c) and valid(c.SkeletalMesh) and c.bVisible == true and c.bHiddenInGame ~= true and a.bHidden ~= true
  end)
  return ok
end

-- Build/apply complete character appearance for a remote peer.
-- Returns true if character head & outfit were initialized cleanly.
function M.applyCharacterAppearance(rec, pid, pdata, world, fallbackLookText)
  local smaClass = M.getSmaClass()
  if not valid(smaClass) then return false end

  local peerLookText = ipc.readPeerLook(pid)
  local usedFallback = (peerLookText == nil)
  local lookText = peerLookText or fallbackLookText
  local look = app.parseLook(lookText)

  local headMesh = M.loadAsset(look["head.mesh"])
  if not headMesh then
    ipc.log("peer " .. pid .. ": head asset not loaded (" .. tostring(look["head.mesh"]) .. "), using fallback")
    if fallbackLookText then
      local fb = app.parseLook(fallbackLookText)
      headMesh = M.loadAsset(fb["head.mesh"])
      if headMesh then
        look = fb
        usedFallback = true
      end
    end
  end
  if not headMesh then return false end

  local spawnLoc = { X = pdata.x, Y = pdata.y, Z = pdata.z }
  local spawnRot = { Pitch = pdata.pitch or 0, Yaw = pdata.yaw or 0, Roll = pdata.roll or 0 }
  local stats = { dmi = 0, textures = 0 }

  local okHead, head = pcall(spawnPiece, world, smaClass, spawnLoc, spawnRot, headMesh, nil, look, "head.mat.", nil, stats)
  if not (okHead and valid(head)) then
    ipc.log("peer " .. pid .. ": head spawn failed: " .. tostring(head))
    return false
  end

  rec.head = head
  rec.look = look
  rec.usedFallback = usedFallback
  -- Record the attempted look_ver even on fallback so we NEVER infinite-loop rebuilding every second!
  rec.lookVer = pdata.look_ver or 0
  rec.name = pdata.name
  rec.is_ghost = pdata.is_ghost
  rec.pos = { X = spawnLoc.X, Y = spawnLoc.Y, Z = spawnLoc.Z }
  rec.yaw = spawnRot.Yaw
  rec.missTicks = 0
  rec.playing, rec.playingAt, rec.rate, rec.clipCache, rec.clipTried = nil, nil, nil, nil, nil

  local leader = head.SkeletalMeshComponent
  local n = tonumber(look.pieces or "0") or 0
  local spawned = 0
  for i = 1, n do
    local m = M.loadAsset(look["piece." .. i .. ".mesh"])
    if m then
      local okP, pieceActor = pcall(
        spawnPiece, world, smaClass, spawnLoc, spawnRot, m,
        look["piece." .. i .. ".socket"], look, "piece." .. i .. ".mat.", leader, stats
      )
      if okP and valid(pieceActor) then
        rec.extras[#rec.extras + 1] = pieceActor
        spawned = spawned + 1
      end
    end
  end

  local wandMesh = M.loadAsset(look["wand.mesh"])
  if wandMesh then
    local okW, w, sock, manual = pcall(spawnWandPiece, world, smaClass, spawnLoc, spawnRot, wandMesh, look, leader, stats)
    if okW and valid(w) then
      rec.wand = w
      rec.wandSocket = sock
      rec.wandManual = manual == true
      ipc.log(string.format("peer %d wand attached: socket=%s manual=%s", pid, tostring(sock or "none"), tostring(rec.wandManual)))
    end
  end

  local shownCount = 0
  for _, a in ipairs(rec.extras) do
    if M.isActorShown(a) then shownCount = shownCount + 1 end
  end
  rec.piecesShown = shownCount
  rec.piecesTotal = n
  rec.ready = M.isActorShown(head) and (spawned > 0 or n == 0)

  ipc.log(string.format(
    "peer %d (%s%s): APPEARANCE BUILT ready=%s fallback=%s head=%s pieces=%d/%d dmi=%d tex=%d pos=(%.0f,%.0f,%.0f)",
    pid, tostring(rec.name), rec.is_ghost and ", GHOST" or "",
    tostring(rec.ready), tostring(rec.usedFallback == true), tostring(M.isActorShown(head)),
    shownCount, n, stats.dmi, stats.textures, spawnLoc.X, spawnLoc.Y, spawnLoc.Z
  ))
  return rec.ready
end

return M
