-- ipc.lua (v0.2): Zero-flicker atomic file IPC + logging between UE4SS Lua and p2p_daemon.py
local M = {}

local dirCache = nil
local logFile = nil

function M.dir()
  if dirCache then return dirCache end
  local base = os.getenv("LOCALAPPDATA") or "."
  local d = base .. "\\HogwartsP2PCoop"
  local probe = io.open(d .. "\\.exists", "w")
  if probe then
    probe:close()
  else
    os.execute('mkdir "' .. d .. '" 2>nul')
    os.execute('mkdir "' .. d .. '\\peer_looks" 2>nul')
  end
  dirCache = d
  return d
end

function M.log(msg)
  local line = "[HogwartsP2PCoop] " .. tostring(msg)
  print(line .. "\n")
  pcall(function()
    if not logFile then logFile = io.open(M.dir() .. "\\mod.log", "a") end
    if logFile then
      logFile:write(os.date("%H:%M:%S ") .. line .. "\n")
      logFile:flush()
    end
  end)
end

function M.resetLog()
  pcall(function()
    if logFile then logFile:close(); logFile = nil end
    logFile = io.open(M.dir() .. "\\mod.log", "w")
    if logFile then
      logFile:write(os.date("%Y-%m-%d %H:%M:%S ") .. "[HogwartsP2PCoop] Session started\n")
      logFile:flush()
    end
  end)
end

function M.writeAtomic(relPath, content)
  local full = M.dir() .. "\\" .. relPath
  local tmp = full .. ".tmp"
  local f = io.open(tmp, "w")
  if not f then return false end
  f:write(content)
  f:close()
  os.remove(full)
  os.rename(tmp, full)
  return true
end

-- Returns nil if the file is transiently locked mid-os.replace so callers keep last good state!
function M.readFile(relPath)
  local f = io.open(M.dir() .. "\\" .. relPath, "r")
  if not f then return nil end
  local text = f:read("*a")
  f:close()
  if not text or text == "" then return nil end
  return text
end

local cmdSeq = 0
function M.sendCommand(action)
  cmdSeq = cmdSeq + 1
  local ok = M.writeAtomic("cmd.txt", "seq=" .. cmdSeq .. "\naction=" .. tostring(action) .. "\n")
  M.log("cmd -> " .. tostring(action) .. " (seq=" .. cmdSeq .. ", ok=" .. tostring(ok) .. ")")
end

function M.readOverlayCommand()
  local text = M.readFile("overlay_cmd.txt")
  if not text then return nil, nil end
  local seq = tonumber(text:match("seq=(%d+)"))
  local action = text:match("action=([^\r\n]+)")
  if not seq or not action then return nil, nil end
  return seq, action
end

function M.isOverlayAlive()
  local text = M.readFile("overlay_heartbeat.txt")
  if not text then return false end
  local ts = tonumber(text:match("ts=(%d+)"))
  if not ts then return false end
  return (os.time() - ts) <= 6
end

local toggleSeq = 0
function M.sendOverlayToggle(action)
  toggleSeq = toggleSeq + 1
  local cur = M.readFile("overlay_toggle.txt")
  if cur then
    local existing = tonumber(cur:match("seq=(%d+)"))
    if existing and existing >= toggleSeq then
      toggleSeq = existing + 1
    end
  end
  M.writeAtomic("overlay_toggle.txt", "seq=" .. toggleSeq .. "\naction=" .. tostring(action or "toggle") .. "\n")
end

-- Returns (meta, peers) on valid read, or (nil, nil) on transient Windows file lock!
function M.readPeersState()
  local text = M.readFile("peers.state")
  if not text then return nil, nil end
  local meta = nil
  local peers = {}
  for line in text:gmatch("[^\r\n]+") do
    if line:sub(1, 7) == "#daemon" then
      meta = {
        role = line:match("role=(%S+)") or "unknown",
        pid = tonumber(line:match("pid=([%-]?%d+)")) or -1,
        port = tonumber(line:match("port=(%d+)")) or 27777,
        ghost = tonumber(line:match("ghost=(%d+)")) or 0,
        ghost_mode = line:match("ghost_mode=(%S+)") or "off",
        combat = tonumber(line:match("combat=(%d+)")) or 1,
        time = tonumber(line:match("time=(%d+)")) or 0,
      }
    elseif line:sub(1, 5) == "peer=" then
      local payload = line:sub(6)
      local cols = {}
      local idx = 1
      for part in (payload .. "|"):gmatch("([^|]*)|") do
        cols[idx] = part
        idx = idx + 1
      end
      local pid = tonumber(cols[1])
      if pid then
        peers[#peers + 1] = {
          pid = pid,
          name = cols[2] or ("Wizard" .. pid),
          x = tonumber(cols[3]) or 0,
          y = tonumber(cols[4]) or 0,
          z = tonumber(cols[5]) or 0,
          pitch = tonumber(cols[6]) or 0,
          yaw = tonumber(cols[7]) or 0,
          roll = tonumber(cols[8]) or 0,
          speed = tonumber(cols[9]) or 0,
          vz = tonumber(cols[10]) or 0,
          mode = tonumber(cols[11]) or 1,
          flying = tonumber(cols[12]) or 0,
          lumos = tonumber(cols[13]) or 0,
          hp = tonumber(cols[14]) or 100,
          alive = tonumber(cols[15]) or 1,
          in_world = tonumber(cols[16]) or 0,
          look_ver = tonumber(cols[17]) or 0,
          rtt = tonumber(cols[18]) or 0,
          is_ghost = (tonumber(cols[19]) or 0) == 1,
          level = cols[20] or "",
          quest = cols[21] or "",
          ghost_mode = cols[22] or "",
          play_as = cols[23] or "",
          vx = tonumber(cols[24]) or 0,
          vy = tonumber(cols[25]) or 0,
          crouching = tonumber(cols[26]) or 0,
          anim_montage = cols[27] or "",
          anim_pos = tonumber(cols[28]) or 0,
          anim_rate = tonumber(cols[29]) or 1,
          injured = tonumber(cols[30]) or 0,
          ragdoll = tonumber(cols[31]) or 0,
          hit_seq = tonumber(cols[32]) or 0,
          world_hour = tonumber(cols[33]) or -1,
          max_hp = tonumber(cols[34]) or 100,
        }
      end
    end
  end
  if not meta then return nil, nil end
  return meta, peers
end

function M.readPeersCasts()
  local text = M.readFile("peers.casts")
  if not text then return nil end
  local out = {}
  for line in text:gmatch("[^\r\n]+") do
    if line:find("|", 1, true) then
      local cols = {}
      local idx = 1
      for part in (line .. "|"):gmatch("([^|]*)|") do
        cols[idx] = part
        idx = idx + 1
      end
      local pid = tonumber(cols[1])
      local seq = tonumber(cols[2])
      if pid and seq and cols[3] then
        out[pid] = {
          seq = seq,
          kind = cols[3],
          ox = tonumber(cols[4]) or 0,
          oy = tonumber(cols[5]) or 0,
          oz = tonumber(cols[6]) or 0,
          tx = tonumber(cols[7]) or 0,
          ty = tonumber(cols[8]) or 0,
          tz = tonumber(cols[9]) or 0,
          spell = cols[10] or "",
          muzzle_fx = cols[11] or "",
          proj_fx = cols[12] or "",
          impact_fx = cols[13] or "",
          anim_montage = cols[14] or "",
        }
      end
    else
      local pid, seq, kind, tx, ty, tz, spell =
        line:match("^(%d+)%s+(%d+)%s+(%a+)%s+([%-%.%d]+)%s+([%-%.%d]+)%s+([%-%.%d]+)%s*(.*)$")
      if pid and seq and kind then
        out[tonumber(pid)] = {
          seq = tonumber(seq),
          kind = kind,
          ox = 0, oy = 0, oz = 0,
          tx = tonumber(tx) or 0,
          ty = tonumber(ty) or 0,
          tz = tonumber(tz) or 0,
          spell = spell or "",
          muzzle_fx = "", proj_fx = "", impact_fx = "",
        }
      end
    end
  end
  return out
end

function M.readPeersDmg()
  local text = M.readFile("peers.dmg")
  if not text then return nil end
  local out = {}
  for line in text:gmatch("[^\r\n]+") do
    local pid, seq, x, y, z, amt, spell =
      line:match("^(%d+)%s+(%d+)%s+([%-%.%d]+)%s+([%-%.%d]+)%s+([%-%.%d]+)%s+([%-%.%d]+)%s*(.*)$")
    if pid and seq then
      out[tonumber(pid)] = {
        seq = tonumber(seq),
        x = tonumber(x) or 0,
        y = tonumber(y) or 0,
        z = tonumber(z) or 0,
        amt = tonumber(amt) or 15,
        spell = spell or "",
      }
    end
  end
  return out
end

function M.readPeersRevive()
  local text = M.readFile("peers.revive")
  if not text then return nil end
  local out = {}
  for line in text:gmatch("[^\r\n]+") do
    local pid, seq = line:match("^(%d+)%s+(%d+)")
    if pid and seq then out[tonumber(pid)] = tonumber(seq) end
  end
  return out
end

function M.readPeersEnemies()
  local text = M.readFile("peers.enemies")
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
    local eid = cols[2]
    if pid and eid and eid ~= "" then
      out[#out + 1] = {
        pid = pid,
        eid = eid,
        x = tonumber(cols[3]) or 0,
        y = tonumber(cols[4]) or 0,
        z = tonumber(cols[5]) or 0,
        yaw = tonumber(cols[6]) or 0,
        hp = tonumber(cols[7]) or 0,
        alive = tonumber(cols[8]) or 1,
        ragdoll = tonumber(cols[9]) or 0,
      }
    end
  end
  return out
end

function M.readPeerLook(pid)
  return M.readFile("peer_looks\\peer_" .. tostring(pid) .. ".look")
end

return M
