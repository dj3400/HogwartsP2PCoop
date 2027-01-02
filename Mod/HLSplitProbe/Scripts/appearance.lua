-- appearance.lua: Reads the local player's full Hogwarts Legacy character look
-- (head skeletal mesh, all visible hair/robe/outfit pieces, wand mesh & socket,
--  dynamic material colors/textures, and locomotion/cast animation asset paths).
local M = {}

local function valid(o) return o ~= nil and o:IsValid() end

local function pathOf(o)
  local s = nil
  pcall(function() if valid(o) then s = o:GetFullName() end end)
  if not s then return nil end
  return s:match("^%S+%s+(.+)$") or s
end
M.pathOf = pathOf

local function isTransient(p)
  return p == nil or p:find("/Engine/Transient", 1, true) ~= nil
end
M.isTransient = isTransient

local H = "/Game/Animation/Human/"
local function hu(n) return H .. n .. "." .. n end

M.OWN_CLIPS = {
  idle = hu("Hu_BM_RF_Idle_anm"),
  walk = hu("Hu_BM_LF_Walk_Loop_Fwd_anm"),
  jog  = hu("Hu_BM_LF_Jog_Loop_Fwd_anm"),
  run  = hu("Hu_BM_Sprint_Loop_Fwd_anm"),
  fall = hu("Hu_BM_Fall_Loop_v2_anm"),
}

M.CAST_CLIPS = {
  light = {
    hu("Hu_Cmbt_Atk_Cast_Fwd_Lht_03_anm"),
    hu("Hu_Cmbt_Atk_Cast_Fwd_Lht_04_anm"),
    hu("Hu_Cmbt_Atk_Cast_Fwd_Lht_05_anm"),
    hu("Hu_Cmbt_Atk_Cast_Fwd_Lht_06_anm"),
    hu("Hu_Cmbt_Atk_Cast_Fwd_Lht_07_anm"),
  },
  heavy = {
    hu("Hu_Cmbt_Atk_Cast_Fwd_Hvy_03_anm"),
    hu("Hu_Cmbt_Atk_Cast_Fwd_Hvy_04_anm"),
    hu("Hu_Cmbt_Atk_Cast_Fwd_Hvy_09_anm"),
  },
  -- Upright wand-raise cast (replaces crouching Hu_Cmbt_Protego_Melee_Fwd_anm)
  protego = {
    hu("Hu_Cmbt_Atk_Cast_Fwd_Lht_04_anm"),
  },
}

local function isRuntimeInstance(p)
  if p == nil or p == "" then return true end
  if p:find("/Engine/Transient", 1, true) ~= nil then return true end
  if p:find(":", 1, true) ~= nil then return true end
  if p:find("MaterialInstanceDynamic", 1, true) ~= nil then return true end
  return false
end

local function materialId(m)
  local cur = m
  for _ = 1, 6 do
    if not valid(cur) then return nil end
    local p = pathOf(cur)
    if p and not isRuntimeInstance(p) then
      return p
    end
    local parent = nil
    pcall(function() parent = cur.Parent end)
    if not valid(parent) or parent == cur then break end
    cur = parent
  end
  return nil
end

local function paramsOf(m)
  local v, s, t = {}, {}, {}
  pcall(function()
    m.VectorParameterValues:ForEach(function(_, e)
      local pv = e:get()
      local c = pv.ParameterValue
      v[#v + 1] = { pv.ParameterInfo.Name:ToString(), string.format("%.4g,%.4g,%.4g,%.4g", c.R, c.G, c.B, c.A) }
    end)
  end)
  pcall(function()
    m.ScalarParameterValues:ForEach(function(_, e)
      local pv = e:get()
      s[#s + 1] = { pv.ParameterInfo.Name:ToString(), string.format("%.4g", pv.ParameterValue) }
    end)
  end)
  pcall(function()
    m.TextureParameterValues:ForEach(function(_, e)
      local pv = e:get()
      t[#t + 1] = { pv.ParameterInfo.Name:ToString(), pathOf(pv.ParameterValue) or "" }
    end)
  end)
  return v, s, t
end

local function matParams(m, pre, lines)
  local p = pathOf(m)
  if not isTransient(p) and not (p and p:find(":", 1, true)) then return end
  local parent = nil
  pcall(function() parent = m.Parent end)
  local pv, ps, pt = {}, {}, {}
  if valid(parent) then
    local a, b, c = paramsOf(parent)
    for _, e in ipairs(a) do pv[e[1]] = e[2] end
    for _, e in ipairs(b) do ps[e[1]] = e[2] end
    for _, e in ipairs(c) do pt[e[1]] = e[2] end
  end
  local v, s, t = paramsOf(m)
  local n = 0
  for _, e in ipairs(v) do
    local pname = e[1]
    if not (pname:find("SkinFX", 1, true) or pname:find("Hotspot", 1, true)) and pv[pname] ~= e[2] then
      n = n + 1
      lines[#lines + 1] = pre .. "v." .. n .. "=" .. pname .. "|" .. e[2]
    end
  end
  n = 0
  for _, e in ipairs(s) do
    local pname = e[1]
    -- Skip rapidly-changing facial morphs and transient SkinFX effect scalars
    if not (pname:match("^[a-z_]+$") or pname == "O" or pname:find("SkinFX", 1, true) or pname:find("Hotspot", 1, true)) and ps[pname] ~= e[2] then
      n = n + 1
      lines[#lines + 1] = pre .. "s." .. n .. "=" .. pname .. "|" .. e[2]
    end
  end
  n = 0
  for _, e in ipairs(t) do
    local tp = e[2]
    if tp ~= "" and not isTransient(tp) and not tp:find(":", 1, true) and pt[e[1]] ~= tp then
      n = n + 1
      lines[#lines + 1] = pre .. "t." .. n .. "=" .. e[1] .. "|" .. tp
    end
  end
end

local function addMaterials(comp, pre, lines)
  local seen = {}
  local count = 0
  pcall(function() count = math.min(comp:GetNumMaterials(), 16) end)
  for k = 0, count - 1 do
    local m = nil
    pcall(function() m = comp:GetMaterial(k) end)
    local id = materialId(m)
    if id then
      lines[#lines + 1] = pre .. "mat." .. k .. "=" .. id
      local own = {}
      matParams(m, "", own)
      if #own > 0 then
        local sig = table.concat(own, "\n")
        if seen[sig] then
          lines[#lines + 1] = pre .. "mat." .. k .. ".same=" .. seen[sig]
        else
          seen[sig] = tostring(k)
          for _, l in ipairs(own) do lines[#lines + 1] = pre .. "mat." .. k .. "." .. l end
        end
      end
    end
  end
end

local function childrenOf(comp)
  local out = {}
  pcall(function()
    comp.AttachChildren:ForEach(function(_, el)
      local c = el:get()
      if valid(c) then out[#out + 1] = c end
    end)
  end)
  return out
end

local skelClass = nil
local function isSkel(c)
  local ok = false
  pcall(function()
    if not valid(skelClass) then skelClass = StaticFindObject("/Script/Engine.SkeletalMeshComponent") end
    ok = c:IsA(skelClass)
  end)
  return ok
end

local wandLines = nil

function M.readLook(pawn)
  if not valid(pawn) then return nil end
  local lines = {}
  local head = nil
  pcall(function() head = pawn.Mesh end)
  if not valid(head) then return nil end
  local headMesh = nil
  pcall(function() headMesh = pathOf(head.SkeletalMesh) end)
  if not headMesh or isTransient(headMesh) then return nil end

  lines[#lines + 1] = "v=1"
  lines[#lines + 1] = "head.mesh=" .. headMesh
  pcall(addMaterials, head, "head.", lines)

  local n = 0
  local function addPiece(c)
    if n >= 24 or not isSkel(c) then return end
    local mesh = nil
    pcall(function() mesh = pathOf(c.SkeletalMesh) end)
    if mesh and not isTransient(mesh) and mesh:find("/Wands/", 1, true) then
      if not wandLines or wandLines.mesh ~= mesh then
        local w = { "wand.mesh=" .. mesh }
        local socket = ""
        local cur = c
        for _ = 1, 5 do
          if not valid(cur) then break end
          local s = ""
          pcall(function() s = cur:GetAttachSocketName():ToString() end)
          if s and s ~= "None" and s ~= "" then
            socket = s
            break
          end
          local parent = nil
          pcall(function() parent = cur.AttachParent end)
          cur = parent
        end
        if socket ~= "None" and socket ~= "" then
          w[#w + 1] = "wand.socket=" .. socket:gsub("[^%w_]", "_")
        end
        pcall(addMaterials, c, "wand.", w)
        wandLines = w
        wandLines.mesh = mesh
      end
      return
    end

    local visible = true
    pcall(function() visible = c.bVisible and not c.bHiddenInGame end)
    if not mesh or isTransient(mesh) or not visible then return end
    n = n + 1
    local name, socket = "piece", ""
    pcall(function() name = c:GetFName():ToString() end)
    pcall(function() socket = c:GetAttachSocketName():ToString() end)
    local pre = "piece." .. n .. "."
    lines[#lines + 1] = pre .. "name=" .. name:gsub("[^%w_]", "_")
    lines[#lines + 1] = pre .. "mesh=" .. mesh
    if socket ~= "None" and socket ~= "" then
      lines[#lines + 1] = pre .. "socket=" .. socket:gsub("[^%w_]", "_")
    end
    pcall(addMaterials, c, pre, lines)
  end

  local seenComps = {}
  local headAddr = nil
  pcall(function() headAddr = head:GetAddress() end)
  if headAddr then seenComps[headAddr] = true end

  local function walkChildren(parentComp, depth)
    if depth > 3 then return end
    for _, c in ipairs(childrenOf(parentComp)) do
      local addr = nil
      pcall(function() addr = c:GetAddress() end)
      if addr and not seenComps[addr] then
        seenComps[addr] = true
        addPiece(c)
        walkChildren(c, depth + 1)
      end
    end
  end

  walkChildren(head, 1)
  local rootComp = nil
  pcall(function() rootComp = pawn.RootComponent end)
  if valid(rootComp) and rootComp ~= head then
    walkChildren(rootComp, 1)
  end

  for _, l in ipairs(wandLines or {}) do lines[#lines + 1] = l end
  for _, kind in ipairs({ "idle", "walk", "run", "fall" }) do
    lines[#lines + 1] = "anim." .. kind .. "=" .. M.OWN_CLIPS[kind]
  end
  for _, kind in ipairs({ "light", "heavy", "protego" }) do
    for i, c in ipairs(M.CAST_CLIPS[kind]) do
      lines[#lines + 1] = "cast." .. kind .. "." .. i .. "=" .. c
    end
  end
  lines[#lines + 1] = "pieces=" .. n
  return table.concat(lines, "\n") .. "\n"
end

function M.lookShape(look)
  return (look:gsub("[^\n]*%.mat%.%d+%.[vst]%.%d+=[^\n]*\n", ""):gsub("[^\n]*%.mat%.%d+%.same=[^\n]*\n", ""))
end

function M.parseLook(text)
  local t = {}
  if not text then return t end
  for line in text:gmatch("[^\r\n]+") do
    local k, v = line:match("^([a-z0-9_.]+)=(.*)$")
    if k then t[k] = v end
  end
  return t
end

return M
