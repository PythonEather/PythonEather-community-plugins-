--[=[ @plugin
{
  "id": "game.block_front",
  "name": "Block Front",
  "version": "0.3.0",
  "icon": "🪖",
  "description": "Blocky 3D team shooter on a 384 m hilly terrain map. Conquest: capture A, B, C, D. US vs RU, M4A1, Glock, sniper, grenades, drivable Leopard 2A8 and an AI T-90M.",
  "permissions": ["screen"],
  "display": "landscape",
  "callBudgetMs": 1000
}
]=]

-- =====================================================================
--  BLOCK FRONT  v0.2.0
--  Blocky team shooter, offline, bots only.
--  Mode: CONQUEST. 50 vs 50 (you + 49 allies vs 50 enemies and an
--  AI-driven T-90M). Capture objectives A-D and score kills. First team
--  to GOAL points wins. Left thumb: move. Right thumb: look.
-- =====================================================================

local floor, sin, cos, sqrt, rad, deg, max, min, random, abs, atan =
  math.floor, math.sin, math.cos, math.sqrt, math.rad, math.deg, math.max, math.min, math.random, math.abs, math.atan

-- ---------- tunables ----------
local CELL         = 2.0     -- metres per map cell
local EYE_H        = 1.6
local RADIUS       = 0.34
local WALK, RUN    = 4.6, 6.6
local BOT_SPEED    = 4.2
local LOOK_SENS    = 0.22    -- degrees per dp
local RENDER_SCALE = 0.55    -- 3D resolution. Lower = faster and chunkier
local BASE_FOV     = 70
local GOAL         = 2500    -- team points to win (big: kills, captures and flag ticks add up fast)
local TIME_LIMIT   = 1800    -- seconds
local KILL_PTS     = 10
local FLAG_R       = 7.0     -- capture radius of each objective
local FLAG_PTS     = 3       -- points per owned objective every 5 seconds
local FLAG_CAP     = 50      -- points for capturing an objective
local RESPAWN_BOT  = 3
local RESPAWN_PL   = 3
local BOT_ACC      = 0.50    -- bot accuracy, 0.3 easy, 0.5 normal, 0.7 hard
local BOT_REACT    = 0.45    -- seconds a bot needs to react to a new enemy
local DEBUG        = false

local function clamp(v, a, b) if v < a then return a elseif v > b then return b end return v end
local function lerp(a, b, t) return a + (b - a) * t end
local function angdiff(a, b) return ((a - b + 540) % 360) - 180 end

local function shade(hex, k)
  if type(hex) ~= "string" then
    if not SHADE_WARNED then SHADE_WARNED = true; kb.log("block_front: shade(nil) k=" .. tostring(k)) end
    hex = "#9a9a9a"
  end
  local r = tonumber(hex:sub(2, 3), 16) or 128
  local g = tonumber(hex:sub(4, 5), 16) or 128
  local b = tonumber(hex:sub(6, 7), 16) or 128
  r = clamp(floor(r * k + 0.5), 0, 255)
  g = clamp(floor(g * k + 0.5), 0, 255)
  b = clamp(floor(b * k + 0.5), 0, 255)
  return string.format("#%02x%02x%02x", r, g, b)
end

-- ---------- map ----------
-- '.' open  '#' wall (6 m)  'W' window wall  'c' crate  'b' barricade  'T' tree
local GW, GH = 250, 250          -- 500 x 500 m battlefield
local MAPT, CELLCOL = {}, {}
local SOLIDA = {}                 -- flat solid grid, z * GW + x -> true/false (see solidAt)
for z = 1, GH do
  MAPT[z], CELLCOL[z] = {}, {}
  for x = 1, GW do MAPT[z][x] = "." end
end
-- placement offset and mirror, used to drop one layout in several places
local OX, OZ, TX, TZ = 0, 0, false, false
local function tr(x, z)
  if TX then x = GW + 1 - x end
  if TZ then z = GH + 1 - z end
  return x + OX, z + OZ
end
local function setc(x, z, c, col)
  x, z = tr(x, z)
  if x >= 1 and x <= GW and z >= 1 and z <= GH then
    MAPT[z][x] = c
    if col then CELLCOL[z][x] = col end
  end
end

-- ---------- terrain hills (terrain/paris_hills.json) ----------
-- Globals on purpose: this script sits at Lua's limit of 200 locals.
TERR = { on = false, file = "terrain/paris_hills.json", place = nil, H = {} }
function groundY(x, z)
  if not TERR.on then return 0 end
  local cx, cz = floor(x / CELL) + 1, floor(z / CELL) + 1
  if cx < 1 or cz < 1 or cx > GW or cz > GH then return 0 end
  local key = cz * GW + cx
  local v = TERR.H[key]
  if v == nil then
    local ok, h = pcall(kb.terrainHeight, TERR.file, x, z, TERR.place)
    v = (ok and type(h) == "number") and h or 0
    TERR.H[key] = v
  end
  return v
end
function initTerrain()
  TERR.H = {}
  TERR.on = false
  if DESERT then TERR.file = "terrain/desert.json"
    TERR.place = { pos = { GW * CELL / 2, 0, GH * CELL / 2 }, scale = { 1, 1, 1 } }
    local ok, h = pcall(kb.terrainHeight, TERR.file, GW * CELL / 2, GH * CELL / 2, TERR.place)
    TERR.on = ok and type(h) == "number"
  end
  kb.log("block_front: terrain hills " .. (TERR.on and "on" or "off (flat ground)"))
end

local ROOFS = {}
local function building(x0, z0, x1, z1, col, doors, parts)
  for x = x0, x1 do
    for z = z0, z1 do
      if x == x0 or x == x1 or z == z0 or z == z1 then
        local corner = (x == x0 or x == x1) and (z == z0 or z == z1)
        local i = (x == x0 or x == x1) and z or x
        setc(x, z, ((not corner) and i % 3 == 0) and "W" or "#", col)
      end
    end
  end
  for _, d in ipairs(doors) do setc(d[1], d[2], ".") end
  for _, p in ipairs(parts or {}) do
    for x = p[1], p[3] do
      for z = p[2], p[4] do setc(x, z, "#", shade(col, 0.85)) end
    end
  end
  local ax, az = tr(x0, z0)
  local bx, bz = tr(x1, z1)
  ROOFS[#ROOFS + 1] = { min(ax, bx), min(az, bz), max(ax, bx), max(az, bz), col }
end

-- border
for i = 1, GW do setc(i, 1, "#"); setc(i, GH, "#") end
for i = 1, GH do setc(1, i, "#"); setc(GW, i, "#") end

OX, OZ = 43, 43                  -- the old town now sits in the middle of the big map
building(4, 4, 13, 12, "#c9b48a", { { 8, 12 }, { 13, 8 }, { 4, 7 } }, { { 9, 5, 9, 9 } })
building(17, 3, 24, 10, "#a8553f", { { 20, 10 }, { 21, 10 }, { 17, 7 }, { 24, 6 } }, { { 20, 4, 20, 6 } })
building(28, 5, 36, 13, "#9aa1a8", { { 28, 9 }, { 32, 13 }, { 36, 9 } }, { { 32, 6, 32, 10 } })
building(4, 17, 11, 25, "#d9d4c7", { { 11, 21 }, { 7, 17 }, { 4, 22 } }, { { 8, 18, 8, 22 } })
building(29, 18, 36, 26, "#8c9378", { { 29, 22 }, { 33, 26 }, { 36, 20 } }, { { 33, 19, 33, 23 } })
building(5, 30, 14, 37, "#bfa57a", { { 9, 30 }, { 14, 34 } }, { { 10, 31, 10, 34 } })
building(17, 31, 23, 37, "#9b4a3a", { { 20, 31 }, { 17, 34 }, { 23, 34 } }, {})
building(27, 30, 36, 37, "#8a96a3", { { 31, 30 }, { 27, 34 }, { 36, 34 } }, { { 31, 32, 31, 35 } })
building(18, 19, 22, 23, "#a6a39a", { { 20, 19 }, { 20, 23 }, { 18, 21 }, { 22, 21 } }, {})

for _, p in ipairs({ { 15, 15 }, { 16, 15 }, { 24, 15 }, { 25, 15 }, { 14, 28 }, { 15, 28 }, { 25, 28 }, { 26, 28 },
                     { 34, 15 }, { 34, 16 }, { 6, 27 }, { 7, 27 }, { 16, 22 } }) do setc(p[1], p[2], "b") end
for _, p in ipairs({ { 16, 21 }, { 25, 19 }, { 25, 25 }, { 19, 26 }, { 21, 26 }, { 14, 17 }, { 26, 17 }, { 14, 23 },
                     { 2, 14 }, { 38, 24 }, { 3, 33 }, { 23, 13 } }) do setc(p[1], p[2], "c") end
for _, p in ipairs({ { 3, 10 }, { 3, 16 }, { 14, 14 }, { 27, 14 }, { 38, 10 }, { 38, 22 }, { 38, 30 }, { 12, 28 },
                     { 28, 28 }, { 2, 34 }, { 15, 38 }, { 25, 38 }, { 38, 38 }, { 24, 12 }, { 12, 15 } }) do setc(p[1], p[2], "T") end

local MAPT0 = {}                  -- untouched copy, restored every match
-- =====================================================================
--  BIG MAP. The old town stays as the centre (offset 30). Around it:
--  two bases with wide vehicle bays, four villages, ridges, forests.
--  Lanes 8 m wide or more stay open for MBT, APC and IFV later.
-- =====================================================================
OX, OZ = 0, 0

local ROCKS, GPATCH = {}, {}      -- merged blocks, one scene object each

local function rock(x0, z0, x1, z1, col)
  for x = x0, x1 do
    for z = z0, z1 do setc(x, z, "R") end
  end
  local ax, az = tr(x0, z0)
  local bx, bz = tr(x1, z1)
  ROCKS[#ROCKS + 1] = { min(ax, bx), min(az, bz), max(ax, bx), max(az, bz), col or "#7d7a72" }
end
local function field(x0, z0, x1, z1, col)
  local ax, az = tr(x0, z0)
  local bx, bz = tr(x1, z1)
  GPATCH[#GPATCH + 1] = { min(ax, bx), min(az, bz), max(ax, bx), max(az, bz), col }
end
local function forest(x0, z0, x1, z1, step)
  for x = x0, x1, step do
    for z = z0, z1, step do setc(x + (z % 2), z, "T") end
  end
end
local function props(ch, list)
  for _, p in ipairs(list) do setc(p[1], p[2], ch) end
end
-- run fn mirrored four ways (x and z), or two ways (x only)
local function sym(fn, onlyX)
  for _, t in ipairs({ { false, false }, { true, false }, { false, true }, { true, true } }) do
    if not (onlyX and t[2]) then
      TX, TZ = t[1], t[2]
      fn()
    end
  end
  TX, TZ = false, false
end

-- map edge ridge, 6 m thick
rock(2, 2, GW - 1, 4, "#6f6c64")
rock(2, GH - 3, GW - 1, GH - 1, "#6f6c64")
rock(2, 5, 4, GH - 4, "#6f6c64")
rock(GW - 3, 5, GW - 1, GH - 4, "#6f6c64")

-- hills and ridges
sym(function()
  rock(5, 20, 8, 25, "#7d7a72")
  rock(22, 28, 26, 32, "#847f73")
  rock(34, 12, 41, 14, "#7a776e")
end)

-- four villages
sym(function()
  building(12, 12, 18, 18, "#c2a77d", { { 15, 18 }, { 18, 15 } }, {})
  building(14, 23, 20, 28, "#a05a45", { { 17, 23 }, { 20, 26 } }, {})
  props("b", { { 24, 19 }, { 25, 19 }, { 24, 22 } })
  props("c", { { 22, 17 }, { 23, 25 } })
end)

-- two bases (west = US, east = RU), each with two vehicle bays (8 m doors)
sym(function()
  building(6, 34, 15, 41, "#7e8a72", { { 15, 36 }, { 15, 37 }, { 15, 38 }, { 15, 39 } }, {})
  building(6, 60, 15, 67, "#7e8a72", { { 15, 62 }, { 15, 63 }, { 15, 64 }, { 15, 65 } }, {})
  props("b", { { 14, 47 }, { 14, 48 }, { 14, 49 }, { 14, 52 }, { 14, 53 }, { 14, 54 } })
  props("c", { { 12, 47 }, { 12, 54 } })
  field(5, 46, 16, 55, "#6b6f73")
end, true)

-- open ground: cover, forest edges, fields
sym(function()
  props("b", { { 22, 37 }, { 23, 37 }, { 26, 41 }, { 27, 41 }, { 28, 41 }, { 38, 27 }, { 39, 27 } })
  props("c", { { 20, 40 }, { 29, 36 }, { 24, 43 }, { 36, 29 } })
  forest(35, 16, 41, 19, 3)
  field(6, 6, 10, 20, "#93a05d")
  field(34, 5, 42, 11, "#a39a5a")
  field(24, 34, 30, 40, "#7f9a55")
end)

-- =====================================================================
--  CONQUEST OUTSKIRTS. Cover rings around A and D, sandbags and crates
--  at B and C, flank hills, forest belts and two flat vehicle parks
--  reserved for future vehicles.
-- =====================================================================
props("b", { { 32, 48 }, { 32, 50 }, { 32, 52 }, { 36, 48 }, { 36, 56 }, { 31, 55 } })
props("c", { { 34, 55 }, { 30, 49 } })
props("b", { { 96, 48 }, { 96, 50 }, { 96, 52 }, { 92, 48 }, { 92, 56 }, { 97, 55 } })
props("c", { { 94, 55 }, { 98, 49 } })
props("b", { { 62, 26 }, { 66, 26 }, { 62, 30 }, { 61, 28 } })
props("c", { { 66, 30 }, { 64, 24 } })
props("b", { { 62, 99 }, { 66, 99 }, { 66, 103 }, { 67, 101 } })
props("c", { { 62, 103 }, { 64, 105 } })
props("T", { { 40, 22 }, { 48, 14 }, { 80, 14 }, { 88, 22 }, { 52, 20 }, { 76, 20 },
             { 40, 106 }, { 48, 114 }, { 80, 114 }, { 88, 106 }, { 52, 108 }, { 76, 108 } })
rock(14, 40, 18, 44, "#7d7a72")
rock(110, 40, 114, 44, "#7d7a72")
rock(20, 84, 24, 88, "#847f73")
rock(104, 84, 108, 88, "#847f73")
rock(56, 6, 60, 10, "#6f6c64")
rock(68, 118, 72, 122, "#6f6c64")
forest(46, 38, 58, 44, 3)
forest(70, 84, 82, 90, 3)
forest(88, 62, 96, 68, 3)
forest(32, 60, 40, 66, 3)
field(24, 46, 28, 58, "#93a05d")
field(100, 46, 104, 58, "#a39a5a")
field(58, 20, 70, 26, "#6b6f73")
field(58, 102, 70, 108, "#6b6f73")

-- =====================================================================
--  NATURE. Bushes (soft cover, tanks crush them), grass tufts, extra
--  woods and rock outcrops, colour patches so the ground is not one
--  flat sheet of green.
-- =====================================================================
function meadow(x0, z0, x1, z1, step)
  for x = x0, x1, step do
    for z = z0, z1, step do
      if MAPT[z][x] == "." then setc(x, z, "g", ((x + z) % 2 == 0) and "#6d8a3a" or "#5d7a34") end
    end
  end
end
meadow(20, 38, 42, 46, 5)
meadow(86, 38, 108, 46, 5)
meadow(20, 82, 42, 90, 5)
meadow(86, 82, 108, 90, 5)
meadow(46, 8, 82, 20, 5)
meadow(46, 108, 82, 120, 5)
meadow(8, 8, 22, 22, 5)
meadow(106, 8, 120, 22, 5)
meadow(8, 106, 22, 120, 5)
meadow(106, 106, 120, 120, 5)
props("u", { { 46, 46 }, { 47, 49 }, { 50, 46 }, { 78, 50 }, { 79, 47 }, { 76, 46 },
             { 50, 78 }, { 47, 79 }, { 78, 78 }, { 81, 76 }, { 60, 42 }, { 68, 42 },
             { 60, 86 }, { 68, 86 }, { 42, 60 }, { 42, 68 }, { 86, 60 }, { 86, 68 },
             { 20, 30 }, { 22, 33 }, { 108, 30 }, { 106, 33 }, { 20, 98 }, { 22, 95 },
             { 108, 98 }, { 106, 95 }, { 34, 46 }, { 94, 46 }, { 34, 58 }, { 94, 58 } })
forest(16, 54, 24, 58, 3)
forest(104, 54, 112, 58, 3)
forest(56, 12, 72, 18, 3)
forest(56, 110, 72, 116, 3)
forest(26, 20, 34, 26, 3)
forest(94, 20, 102, 26, 3)
forest(26, 102, 34, 108, 3)
forest(94, 102, 102, 108, 3)
rock(30, 6, 33, 9, "#7d7a72")
rock(95, 6, 98, 9, "#7d7a72")
rock(30, 119, 33, 122, "#7d7a72")
rock(95, 119, 98, 122, "#7d7a72")
rock(88, 70, 90, 72, "#847f73")
rock(38, 88, 40, 90, "#847f73")
field(38, 30, 46, 38, "#a3b06a")
field(82, 30, 90, 38, "#a3b06a")
field(38, 90, 46, 98, "#9aa65f")
field(82, 90, 90, 98, "#9aa65f")
field(44, 68, 56, 76, "#7f9a55")
field(72, 68, 84, 76, "#7f9a55")
field(18, 66, 24, 74, "#8fa055")
field(104, 66, 110, 74, "#8fa055")
field(56, 40, 72, 46, "#8a9a4e")
field(56, 82, 72, 88, "#8a9a4e")
field(60, 30, 68, 35, "#c2b280")
field(60, 94, 68, 99, "#c2b280")
field(30, 48, 38, 56, "#c2b280")
field(90, 48, 98, 56, "#c2b280")

for z = 1, GH do MAPT0[z] = { table.unpack(MAPT[z]) } end

-- ---------- Paris battlefield (maps/paris.json) ----------
-- On builds with world files the grid, the static objects, roofs and rock
-- rects all come from the map file instead of the layout above; the built-in
-- layout stays as the fallback. MAPW and loadBattlefield are global on
-- purpose: this script sits at Lua's limit of 200 locals.
MAPW = { objs = {}, cell = {}, roof = {}, cells = {}, on = false }

-- generated 500 m war city, same shape as a kb-map. Streets every 48 m, 12 m wide.
HOUSE = {}
function HOUSE.near(x, z)
  for _, p in ipairs({ { 155, 251 }, { 251, 155 }, { 251, 347 }, { 347, 251 }, { 250, 250 } }) do
    if (x - p[1]) ^ 2 + (z - p[2]) ^ 2 < 4900 then return true end
  end
  return false
end
-- hollow 7x7 cell house: one piece per cell so each breaks alone, 6 m doors east and west
function HOUSE.hollow(add, hx, hz)
  local i0, j0 = floor((hx - 7) / CELL + 0.5), floor((hz - 7) / CELL + 0.5)
  local function wx(i) return (i0 + i) * CELL + 1 end
  local function wz(j) return (j0 + j) * CELL + 1 end
  for i = 0, 6 do
    for j = 0, 6 do
      local ex, ez = i == 0 or i == 6, j == 0 or j == 6
      if ex and ez then
        add("w", "box", wx(i), 3, wz(j), 2, 6, 2, 0, "#7d6f5e")
      elseif ez or (ex and (j == 1 or j == 5)) then   -- window wall
        local sx, sz = ez and 2 or 1, ez and 1 or 2
        add("ws", "box", wx(i), 0.5, wz(j), sx, 1, sz, 0, "#94836d")
        add("ws", "box", wx(i), 4.2, wz(j), sx, 3.6, sz, 0, "#a08e76")
      end
    end
  end
  -- inside: wooden floor, a partition wall with a 2 m doorway, and furniture. Every piece is its own
  -- destructible cell (wall = 2 hits, furniture = 1 hit), so shells and tanks tear the rooms apart.
  add("gp", "box", wx(3), 0.04, wz(3), 12, 0.08, 12, 0, "#6b5640")
  for _, j in ipairs({ 1, 2, 4, 5 }) do add("w", "box", wx(3), 3.0, wz(j), 1, 6, 2, 0, "#b3a58c") end
  -- west room: bedroom and dining table
  add("bar", "box", wx(1), 0.28, wz(1) + 1, 1.6, 0.55, 3.6, 0, "#5b6f86")    -- bed
  add("cr", "box", wx(2), 0.3, wz(1), 1.0, 0.6, 1.0, 0, "#7a5a36")           -- nightstand
  add("cr", "box", wx(2), 0.6, wz(2), 1.4, 1.2, 1.4, 0, "#8a6a3b")           -- crate
  add("cr", "box", wx(1), 0.45, wz(4) + 1, 1.5, 0.9, 3.2, 0, "#7d5e3a")      -- table
  add("cr", "box", wx(2), 0.6, wz(5), 1.2, 1.2, 1.2, 0, "#5a4630")           -- cabinet
  -- east room: kitchen and sofa
  add("bar", "box", wx(5), 0.5, wz(1) + 1, 1.1, 1.0, 3.6, 0, "#9a9487")      -- counter
  add("cr", "box", wx(4), 0.6, wz(1), 1.2, 1.2, 1.2, 0, "#bfc3c6")           -- fridge
  add("cr", "box", wx(4), 0.4, wz(2), 1.5, 0.8, 1.2, 0, "#3a3a3a")           -- tv unit
  add("bar", "box", wx(4) + 1, 0.4, wz(5), 3.6, 0.8, 1.4, 0, "#6a4a4a")      -- sofa
  add("roof", "box", wx(3), 6.2, wz(3), 14, 0.4, 14, 0, "#5a4a40")
end

function warCity()
  local o, n, seed = {}, 0, 7
  local function r() seed = (seed * 75 + 74) % 65537; return seed / 65537 end
  local function add(p, model, x, y, z, sx, sy, sz, yaw, col)
    n = n + 1
    o[#o + 1] = { id = p .. n, model = model, pos = { x, y, z }, scale = { sx, sy, sz }, rot = { 0, yaw or 0, 0 },
                  material = col and { color = col } or nil, nomat = not col }
  end
  add("ground", "box", 250, -0.15, 250, 540, 0.3, 540, 0, "#3b3732")
  for _, w in ipairs({ { 250, 1, 500, 2 }, { 250, 499, 500, 2 }, { 1, 250, 2, 500 }, { 499, 250, 2, 500 } }) do
    add("rock", "box", w[1], 4, w[2], w[3], 8, w[4], 0, "#2b2a29")
  end
  for k = 0, 10 do
    add("road", "box", 250, 0.02, 10 + 48 * k, 496, 0.04, 12, 0, "#222327")
    add("road", "box", 10 + 48 * k, 0.03, 250, 12, 0.04, 496, 0, "#222327")
  end
  -- buildings, one block at a time; columns 0 and 9 keep open base yards
  for i = 0, 9 do
    for j = 0, 9 do
      local cx, cz = 34 + 48 * i, 34 + 48 * j
      local yard = (i == 0 or i == 9) and j >= 3 and j <= 6
      if not yard then
        local t = r()
        if (i >= 3 and i <= 6 and j >= 3 and j <= 6 and t < 0.7) or t < 0.12 then
          add("sky", "wc_tower", cx, 0, cz, 28, 38 + r() * 42, 28, (r() < 0.5) and 0 or 180)
        elseif t < 0.7 then
          for dx = -1, 1, 2 do
            for dz = -1, 1, 2 do
              local m = (r() < 0.6) and "wc_house" or "wc_block"
              local h, yaw = 8 + r() * 6, (r() < 0.5) and 0 or 180
              local hx, hz = cx + dx * 10.5, cz + dz * 10.5
              if HOUSE.near(hx, hz) then HOUSE.hollow(add, hx, hz)
              else add("house", m, hx, 0, hz, 15, h, 15, yaw) end
            end
          end
        else
          add("house", "wc_block", cx, 0, cz - 10.5, 35, 13 + r() * 7, 14, 0)
          add("house", "wc_block", cx, 0, cz + 10.5, 35, 13 + r() * 7, 14, 180)
        end
      end
    end
  end
  -- street clutter: every piece is destructible by the MBT and the IFV
  for k = 0, 10 do
    for s = 0, 9 do
      for axis = 0, 1 do
        local base = (k == 0 or k == 10) and s >= 3 and s <= 6
        for p = 0, base and -1 or 7 do
          local along = 10 + 48 * s + 9 + p * 4.3
          local side = ((p % 2 == 0) and -1 or 1) * ((r() < 0.14) and 1.2 or (3.4 + r() * 1.2))
          local x, z = 10 + 48 * k + side, along
          local yaw = 0
          if axis == 1 then x, z, yaw = along, 10 + 48 * k + side, 90 end
          local t = r()
          if t < 0.24 then add("cr", "wc_car", x, 0, z, 2.1, 1.6, 4.4, yaw)
          elseif t < 0.40 then add("bar", "wc_barrier", x, 0, z, 3.2, 1.1, 1.0, yaw)
          elseif t < 0.54 then add("bar", "wc_hog", x, 0, z, 1.7, 1.5, 1.7, r() * 90)
          elseif t < 0.68 then add("bu", "box", x, 0.45, z, 2.6, 0.9, 0.9, yaw, "#6e5d3e")
          else add("bu", "wc_rubble", x, 0, z, 2.6, 0.8 + r() * 0.5, 2.6, r() * 360) end
        end
      end
    end
  end
  return { objects = o }
end
DESERT = false  -- true = desert map (old generator and terrain still in the project), false = war city
function desertMap()
  local o, n, seed = {}, 0, 11
  local floor, abs, max, min, sqrt, sin, cos = math.floor, math.abs, math.max, math.min, math.sqrt, math.sin, math.cos
  local place = { pos = { 250, 0, 250 }, scale = { 1, 1, 1 } }
  local function r() seed = (seed * 75 + 74) % 65537; return seed / 65537 end
  local function ht(x, z)
    local ok, h = pcall(kb.terrainHeight, "terrain/desert.json", x, z, place)
    return (ok and type(h) == "number") and h or 0
  end
  local function tint(hex, k)
    local rr, gg, bb = tonumber(hex:sub(2, 3), 16), tonumber(hex:sub(4, 5), 16), tonumber(hex:sub(6, 7), 16)
    local function c(v) return string.format("%02x", max(0, min(255, floor(v * k + 0.5)))) end
    return "#" .. c(rr) .. c(gg) .. c(bb)
  end
  -- one object: prefix p decides what the game does with it (w wall, ws/wl window, cr crate, bar low cover,
  -- tr palm, gt scrub, rock, roof, dt = looks only)
  local function add(p, model, x, z, sx, sy, sz, yaw, lift, col, y)
    n = n + 1
    o[#o + 1] = { id = p .. n, model = model, pos = { x, (y or ht(x, z)) + (lift or 0), z },
                  scale = { sx, sy, sz }, rot = { 0, yaw or 0, 0 }, material = col and { color = col } or nil, nomat = not col }
  end
  local function snap(v) return floor(v / 2) * 2 + 1 end
  local occ = {}
  local function cx_(x) return floor(x / 2) + 1 end
  local function isfree(c0, d0, c1, d1)
    for a = c0, c1 do for b = d0, d1 do if occ[b * 1000 + a] then return false end end end
    return true
  end
  local function mark(c0, d0, c1, d1)
    for a = c0, c1 do for b = d0, d1 do occ[b * 1000 + a] = true end end
  end
  local FL = { { 155, 251 }, { 251, 155 }, { 251, 347 }, { 347, 251 } }
  local function banned(x, z)
    if (x < 70 or x > 430) and abs(z - 250) < 75 then return true end    -- spawn lanes stay open
    if x < 6 or x > 494 or z < 6 or z > 494 then return true end
    for _, f in ipairs(FL) do
      if (x - f[1]) ^ 2 + (z - f[2]) ^ 2 < 196 then return true end     -- flag plazas
    end
    return false
  end
  local WALLC = { "#c9a878", "#b98a5a", "#d6bd8d", "#a87c52", "#c2a073", "#e0cda3", "#b59468" }
  local RUGC = { "#8a2f2a", "#2f4f6a", "#a06a2a", "#5a3a5a" }
  local CLOTH = { "#b8382f", "#2f6f9a", "#d9a42a", "#3f8a5a", "#c25a2a" }

  -- a house on the 2 m grid: x0,z0 = centre of the first cell. face = side of the door (n s e w)
  local function house(x0, z0, nx, nz, face, col, opt)
    opt = opt or {}
    local c0, d0 = cx_(x0), cx_(z0)
    mark(c0 - 1, d0 - 1, c0 + nx, d0 + nz)
    local di, dj = floor(nx / 2), floor(nz / 2)
    local door = { face == "w" and 0 or (face == "e" and nx - 1 or di), face == "n" and 0 or (face == "s" and nz - 1 or dj) }
    local door2 = nil
    if nx >= 5 and nz >= 4 and not opt.nodoor2 then
      if face == "n" or face == "s" then door2 = { nx - 1, max(1, dj - 1) } else door2 = { max(1, di - 1), nz - 1 } end
    end
    local hmax = -99
    for i = 0, nx - 1 do
      for j = 0, nz - 1 do
        local px, pz = x0 + i * 2, z0 + j * 2
        if i == 0 or j == 0 or i == nx - 1 or j == nz - 1 then
          local h = ht(px, pz)
          hmax = max(hmax, h)
          local corner = (i == 0 or i == nx - 1) and (j == 0 or j == nz - 1)
          local isdoor = (i == door[1] and j == door[2]) or (door2 and i == door2[1] and j == door2[2])
          if not isdoor then
            local k = 0.9 + r() * 0.2
            local wc = tint(col, k)
            if (not corner) and (i + j) % 3 == 1 and not opt.solid then
              add("ws", "ds_wall", px, pz, 2, 1.3, 2, 0, -0.3, wc, h)
              add("wl", "ds_wall", px, pz, 2, 3.6, 2, 0, 2.4, wc, h)
            else
              add("w", "ds_wall", px, pz, 2, 6.3, 2, (r() < 0.5) and 0 or 90, -0.3, wc, h)
            end
          end
        end
      end
    end
    local mx, mz = x0 + (nx - 1), z0 + (nz - 1)
    local ry = hmax + 6.2
    add("roof", "box", mx, mz, nx * 2, 0.4, nz * 2, 0, 0, tint(col, 0.66), ry)
    -- inside
    local fy = ht(mx, mz)
    if nx >= 4 and nz >= 4 then
      local ix, iz = x0 + 2 + ((r() < 0.5) and 0 or (nx - 3) * 2), z0 + 2 + ((r() < 0.5) and 0 or (nz - 3) * 2)
      add("cr", "box", ix, iz, 1.4, 1, 1.4, 0, 0.5, "#7a5a36", fy)
      add("dt", "box", mx, mz, 2.6, 0.05, 1.8, 0, 0.04, RUGC[floor(r() * 4) + 1], fy)
      if not opt.small then add("dt", "box", x0 + 2, z0 + (nz - 1) * 2 - 2, 0.9, 0.45, 1.9, 0, 0.23, "#6b4a30", fy) end
    end
    -- roof clutter: water tank or a low parapet
    local t = r()
    if t < 0.4 then add("dt", "cyl", mx + 1, mz - 1, 1.3, 1.1, 1.3, 0, 0.5, "#6f7b80", ry + 0.2)
    elseif t < 0.6 then add("dt", "box", mx, mz, nx * 2 - 0.4, 0.5, 0.25, 0, 0.45, tint(col, 0.8), ry + 0.2) end
    return mx, mz
  end

  local function level(x0, z0, nx, nz)
    local hs = { ht(x0, z0), ht(x0 + nx * 2, z0), ht(x0, z0 + nz * 2), ht(x0 + nx * 2, z0 + nz * 2), ht(x0 + nx, z0 + nz) }
    local lo, hi = 999, -999
    for _, h in ipairs(hs) do lo, hi = min(lo, h), max(hi, h) end
    return hi - lo
  end

  local SZ = { { 4, 4 }, { 5, 4 }, { 4, 5 }, { 5, 5 }, { 6, 4 }, { 3, 3 }, { 6, 5 } }
  -- put a house near x,z that looks at the village centre; false if it does not fit
  local function put(x, z, cxv, czv, size, col, opt)
    local nx, nz = size[1], size[2]
    local x0, z0 = snap(x - (nx - 1)), snap(z - (nz - 1))
    local dx, dz = cxv - x, czv - z
    local face = (abs(dx) > abs(dz)) and (dx > 0 and "e" or "w") or (dz > 0 and "s" or "n")
    local c0, d0 = cx_(x0), cx_(z0)
    if not isfree(c0 - 1, d0 - 1, c0 + nx, d0 + nz) then return false end
    for _, p in ipairs({ { x0, z0 }, { x0 + nx * 2, z0 }, { x0, z0 + nz * 2 }, { x0 + nx * 2, z0 + nz * 2 }, { x0 + nx, z0 + nz } }) do
      if banned(p[1], p[2]) then return false end
    end
    if level(x0, z0, nx, nz) > 1.3 then return false end
    house(x0, z0, nx, nz, face, col or WALLC[floor(r() * #WALLC) + 1], opt)
    return true
  end

  local function fence(x, z, len, dir, col)
    for i = 0, len - 1 do
      local px, pz = snap(x + (dir == "x" and i * 2 or 0)), snap(z + (dir == "z" and i * 2 or 0))
      local c, d = cx_(px), cx_(pz)
      if isfree(c, d, c, d) and not banned(px, pz) then
        mark(c, d, c, d)
        add("bar", "ds_wall", px, pz, 2, 1.0, 2, 0, -0.2, tint(col, 0.9 + r() * 0.15))
      end
    end
  end

  local function well(x, z)
    x, z = snap(x), snap(z)
    local c, d = cx_(x), cx_(z)
    mark(c - 1, d - 1, c + 1, d + 1)
    add("bar", "cyl", x, z, 1.8, 1.0, 1.8, 0, -0.1, "#8a7a64")
    add("dt", "box", x - 0.8, z, 0.15, 2.4, 0.15, 0, 0, "#5a4026")
    add("dt", "box", x + 0.8, z, 0.15, 2.4, 0.15, 0, 0, "#5a4026")
    add("dt", "box", x, z, 2.0, 0.15, 0.3, 0, 2.3, "#5a4026")
  end

  local function stall(x, z, yaw)
    x, z = snap(x), snap(z)
    local c, d = cx_(x), cx_(z)
    if not isfree(c - 1, d - 1, c + 1, d + 1) then return end
    mark(c - 1, d - 1, c + 1, d + 1)
    add("cr", "box", x, z, 1.8, 1, 1.2, yaw, 0.5, "#7a5a36")
    add("dt", "box", x, z - 0.2, 3.4, 0.12, 2.6, yaw, 2.3, CLOTH[floor(r() * 5) + 1])
    add("dt", "box", x - 1.5, z + 1.0, 0.14, 2.3, 0.14, 0, 0, "#5a4026")
    add("dt", "box", x + 1.5, z + 1.0, 0.14, 2.3, 0.14, 0, 0, "#5a4026")
  end

  local function palm(x, z)
    local c, d = cx_(x), cx_(z)
    if banned(x, z) or not isfree(c, d, c, d) then return end
    mark(c, d, c, d)
    local s = r()
    add("tr", "ds_palm", x, z, 3.5, 6 + s * 3, 3.5, r() * 360, -0.1)
  end
  local function bush(x, z)
    local c, d = cx_(x), cx_(z)
    if banned(x, z) or not isfree(c, d, c, d) then return end
    local s = r()
    add("gt", "ds_bush", x, z, 1.6 + s, 0.8 + s, 1.6 + s, r() * 360, 0, "#8a8a46")
  end
  local function rock(x, z, big)
    local c, d = cx_(x), cx_(z)
    if banned(x, z) or not isfree(c - 1, d - 1, c + 1, d + 1) then return end
    local s = r()
    local sc = big and 5 or 3
    add("rock", "ds_rock", x, z, sc + s * 4, (big and 3 or 2) + s * 3, sc + s * 3, r() * 360, -0.4, (r() < 0.5) and "#9a7250" or "#8a6a4c")
  end

  local function sandbags(fx, fz)
    for i = 0, 5 do
      local a = i * 1.047 + 0.3
      local px, pz = fx + cos(a) * 9, fz + sin(a) * 9
      local c, d = cx_(px), cx_(pz)
      if isfree(c, d, c, d) then
        mark(c, d, c, d)
        add("bar", "box", px, pz, 2.0, 0.9, 1.0, -a * 57.3 + 90, 0.45, "#a39a7a")
      end
    end
  end

  -- a village: houses on a ring around (vx,vz), yard fences, palms, a well
  local function village(vx, vz, count, rmin, rmax, opt)
    opt = opt or {}
    local placed, tries = 0, 0
    while placed < count and tries < count * 40 do
      tries = tries + 1
      local a, rad = r() * 6.2832, rmin + r() * (rmax - rmin)
      local px, pz = vx + cos(a) * rad, vz + sin(a) * rad
      local sz = SZ[floor(r() * #SZ) + 1]
      if put(px, pz, vx, vz, sz, nil, opt) then
        placed = placed + 1
        if r() < 0.4 then fence(px - 6, pz + 8, 4, "x", "#b59468") end
      end
    end
    if not opt.nowell then well(vx + 4, vz + 4) end
    for i = 1, opt.palms or 6 do
      local a, rad = r() * 6.2832, rmin * 0.6 + r() * (rmax + 10)
      palm(vx + cos(a) * rad, vz + sin(a) * rad)
    end
    for i = 1, opt.bushes or 5 do
      local a, rad = r() * 6.2832, rmin * 0.6 + r() * (rmax + 8)
      bush(vx + cos(a) * rad, vz + sin(a) * rad)
    end
  end

  -- ===== big town in the middle: mosque, minaret, market, houses =====
  do
    local mx0, mz0 = snap(250 - 6), snap(250 - 50)
    house(mx0, mz0, 7, 6, "s", "#e0cda3", { solid = false, nodoor2 = true })
    local mx, mz = mx0 + 6, mz0 + 5
    local ry = ht(mx, mz) + 6.6
    add("dt", "ball", mx, mz, 8, 4.5, 7, 0, 0, "#d9cfa8", ry)
    add("w", "ds_wall", mx0 - 4, mz0, 2, 6.3, 2, 0, -0.3, "#e0cda3")
    add("dt", "box", mx0 - 4, mz0, 1.5, 8, 1.5, 0, 6.0, "#d6c79a")
    add("dt", "ball", mx0 - 4, mz0, 2.0, 2.0, 2.0, 0, 14.4, "#c9b98a")
    add("dt", "box", mx0 - 4, mz0, 2.4, 0.3, 2.4, 0, 10.0, "#b59468")
    mark(cx_(mx0) - 4, cx_(mz0) - 3, cx_(mx0) + 8, cx_(mz0) + 7)
  end
  for i, p in ipairs({ { 229, 229 }, { 273, 229 }, { 225, 273 }, { 277, 275 }, { 205, 251 }, { 297, 251 }, { 251, 205 }, { 251, 295 } }) do
    put(p[1], p[2], 250, 250, SZ[(i * 2) % #SZ + 1], nil, nil)
  end
  village(250, 250, 12, 34, 70, { nowell = true, palms = 4 })
  well(250, 250)
  for i = 0, 5 do
    stall(237 + i * 5.2, 262, 0)
    if i < 4 then stall(239 + i * 6, 238, 0) end
  end

  -- ===== a village at every flag =====
  for _, f in ipairs(FL) do
    village(f[1], f[2], 11, 17, 48, { palms = 10, bushes = 10 })
    sandbags(f[1], f[2])
  end
  -- ===== hamlets with palm groves, and the two edge villages =====
  for _, p in ipairs({ { 125, 145 }, { 375, 145 }, { 125, 355 }, { 375, 355 } }) do
    village(p[1], p[2], 8, 8, 34, { palms = 18, bushes = 12 })
  end
  for _, p in ipairs({ { 250, 50 }, { 250, 450 } }) do
    village(p[1], p[2], 10, 10, 40, { palms = 8, bushes = 6 })
  end
  -- abandoned cars on the roads between towns
  for _, p in ipairs({ { 205, 262 }, { 297, 238 }, { 238, 205 }, { 262, 295 }, { 190, 255 }, { 312, 247 }, { 245, 190 }, { 255, 310 } }) do
    local c, d = cx_(p[1]), cx_(p[2])
    if not banned(p[1], p[2]) and isfree(c - 1, d - 1, c + 1, d + 1) then
      mark(c - 1, d - 1, c + 1, d + 1)
      add("bar", "wc_car", p[1], p[2], 4.4, 1.5, 2.0, 0, 0, tint("#8a5a3a", 0.8 + r() * 0.4))
    end
  end

  -- ===== open desert: rocks, ridge boulders, palms, scrub =====
  for i = 1, 140 do
    local x, z = 20 + r() * 460, 20 + r() * 460
    local t = r()
    if t < 0.5 then rock(x, z, ht(x, z) > 2.5) elseif t < 0.7 then
      local c, d = cx_(x), cx_(z)
      if not banned(x, z) and isfree(c - 1, d - 1, c + 1, d + 1) then
        mark(c - 1, d - 1, c + 1, d + 1)
        add("bar", "ds_rock", x, z, 2.2, 1.2, 2, r() * 360, -0.1, "#7d5c42")
      end
    elseif t < 0.8 then palm(x, z) else bush(x, z) end
  end
  for i = 1, 90 do   -- boulders on the rim ridges
    local band = (r() < 0.5) and -1 or 1
    local x, z = 30 + r() * 440, 250 + band * (205 + r() * 38)
    if r() < 0.3 then x, z = 250 + band * (205 + r() * 38), 30 + r() * 440 end
    if abs(z - 250) > 110 or abs(x - 250) < 120 then rock(x, z, true) end
  end
  for i = 1, 90 do bush(20 + r() * 460, 20 + r() * 460) end
  return { objects = o }
end
function desertMapOld()
  local o, n, seed = {}, 0, 11
  local place = { pos = { 250, 0, 250 }, scale = { 1, 1, 1 } }
  local function r() seed = (seed * 75 + 74) % 65537; return seed / 65537 end
  local function add(p, model, x, z, sx, sy, sz, yaw, lift, col)
    local ok, h = pcall(kb.terrainHeight, "terrain/desert.json", x, z, place)
    n = n + 1
    o[#o + 1] = { id = p .. n, model = model, pos = { x, ((ok and type(h) == "number") and h or 0) + (lift or 0), z },
                  scale = { sx, sy, sz }, rot = { 0, yaw or 0, 0 }, material = col and { color = col } or nil, nomat = not col }
  end
  for _, p in ipairs({ { 229, 229 }, { 251, 225 }, { 273, 231 }, { 225, 251 }, { 277, 253 }, { 231, 275 }, { 253, 279 }, { 273, 271 } }) do
    for i = -2, 2 do
      for j = -2, 2 do
        local ex, ez = math.abs(i) == 2, math.abs(j) == 2
        if (ex or ez) and not (ex and math.abs(j) <= 1) then
          add("w", "ds_wall", p[1] + i * 2, p[2] + j * 2, 2, 3.4, (ex and ez) and 2 or 0.8, (ex and not ez) and 90 or 0, 0, "#b98a5a")
        end
      end
    end
    add("roof", "box", p[1], p[2], 10, 0.3, 10, 0, 3.55, "#8f6a45")
    add("cr", "box", p[1] - 2, p[2] - 2, 1.2, 1, 1.2, 0, 0.5, "#7a5a36")
  end
  for i = 1, 320 do
    local x, z, t, s = 131 + r() * 238, 131 + r() * 238, r(), r()
    local clear = (x - 250) ^ 2 + (z - 250) ^ 2 > 2500
    for _, f in ipairs({ { 251, 155 }, { 155, 251 }, { 251, 347 }, { 347, 251 } }) do
      if (x - f[1]) ^ 2 + (z - f[2]) ^ 2 < 144 then clear = false end
    end
    if clear then
      if t < 0.3 then add("rock", "ds_rock", x, z, 3 + s * 4, 2 + s * 3, 3 + s * 3, r() * 360, -0.4, "#9a7250")
      elseif t < 0.5 then add("bar", "ds_rock", x, z, 2.2, 1.2, 2, r() * 360, -0.1, "#7d5c42")
      elseif t < 0.68 then add("tr", "ds_palm", x, z, 5, 6 + s * 3, 5, r() * 360, -0.1)
      else add("gt", "ds_bush", x, z, 1.6 + s, 0.8 + s, 1.6 + s, r() * 360, 0, "#8a8a46") end
    end
  end
  return { objects = o }
end
function loadBattlefield()
  local function mapRect(px, pz, sx, sz)
    local x0 = clamp(floor((px - sx / 2) / CELL + 0.01) + 1, 1, GW)
    local x1 = clamp(floor((px + sx / 2 - 0.01) / CELL) + 1, 1, GW)
    local z0 = clamp(floor((pz - sz / 2) / CELL + 0.01) + 1, 1, GH)
    local z1 = clamp(floor((pz + sz / 2 - 0.01) / CELL) + 1, 1, GH)
    return x0, x1, z0, z1
  end
  if MAPW.on or not (kb.supports and kb.supports("worldFiles")) then return end
  local ok, map = pcall(DESERT and desertMap or warCity)
  if not ok or type(map) ~= "table" or type(map.objects) ~= "table" then
    kb.log("block_front: maps/paris.json unavailable, using the built-in layout")
    return
  end
  local kinds = { w = "#", ws = "W", wl = "W", vf = "V", cr = "c", bar = "b", bu = "u",
                  tr = "T", tc = "T", tt = "T", gt = "g", rock = "R", bd = "#",
                  hw = "H", jw = "J", wb = "#", wd = "#", house = "J", sky = "H" }
  for z = 1, GH do
    local row = MAPT[z]
    for x = 1, GW do row[x] = "." end
  end
  ROOFS, ROCKS, GPATCH = {}, {}, {}
  for _, o in ipairs(map.objects) do
    local id = tostring(o.id or "")
    local kind = id:match("^[a-z]+") or ""
    local pos, sc = o.pos or {}, o.scale or {}
    local mat = o.material or (o.data and o.data.material) or "#9a9a9a"
    if type(mat) ~= "table" then mat = { color = mat } end
    if type(mat.color) ~= "string" then mat.color = "#9a9a9a" end
    if o.nomat then mat = { specular = 0.05 } end   -- keep the model's own colours
    o.material = mat
    local col = mat.color
    MAPW.objs[#MAPW.objs + 1] = o
    if kind == "roof" then
      local x0, x1, z0, z1 = mapRect(pos[1] or 0, pos[3] or 0, sc[1] or 1, sc[3] or 1)
      ROOFS[#ROOFS + 1] = { x0, z0, x1, z1, col or "#8a7a66" }
      MAPW.roof[#ROOFS] = o
    elseif kind ~= "gp" and kinds[kind] then
      local wsx, wsz = sc[1] or 1, sc[3] or 1
      if o.rot and o.rot[2] % 180 == 90 then wsx, wsz = wsz, wsx end
      local x0, x1, z0, z1 = mapRect(pos[1] or 0, pos[3] or 0, wsx, wsz)
      if kind == "house" or kind == "sky" then
        local rk = { x0, z0, x1, z1 }
        if kind == "sky" then rk.sky = id end   -- a skyscraper gets its own Jolt body so it can leave when it falls
        ROCKS[#ROCKS + 1] = rk
      end
      local nocell = (kind == "rock" or kind == "bd")
      for z = z0, z1 do
        for x = x0, x1 do
          MAPT[z][x] = kinds[kind]
          if not nocell then
            local key = z * GW + x
            MAPW.cell[key] = MAPW.cell[key] or {}
            MAPW.cell[key][#MAPW.cell[key] + 1] = o
            if not MAPW.cells[id] then MAPW.cells[id] = {} end
            MAPW.cells[id][#MAPW.cells[id] + 1] = { x, z }
          end
        end
      end
    end
  end
  for z = 1, GH do MAPT0[z] = { table.unpack(MAPT[z]) } end
  MAPW.on = true
  kb.log("block_front: maps/paris.json loaded, " .. #map.objects .. " objects")
end

local SOLIDC = { ["#"] = true, W = true, c = true, b = true, T = true, R = true, u = true, H = true, J = true }
local function rebuildSolids()
  for z = 1, GH do
    local row, srow = MAPT[z], z * GW
    for x = 1, GW do SOLIDA[srow + x] = SOLIDC[row[x]] == true end
  end
end
local EXT = {
  ["#"] = { { 0, 6.5 } },
  H = { { 0, 90 } },          -- 4-floor apartment block: solid, cannot be destroyed
  J = { { 0, 16 } },           -- 3-floor block: solid, cannot be destroyed
  R = { { 0, 6.5 } },           -- rock and ridge: solid, cannot be destroyed
  W = { { 0, 1.0 }, { 2.4, 6.5 } },
  c = { { 0, 1.2 } },
  b = { { 0, 1.0 } },
  T = { { 0, 5 } },
  u = { { 0, 0.9 } },           -- bush: soft cover, tanks crush it
  V = { { 2.4, 6.5 } },         -- shopfront: open at street level, solid canopy above
}

local US_SPAWN = { { 7, 90 }, { 7, 94 }, { 7, 98 }, { 7, 102 }, { 9, 92 }, { 9, 96 }, { 9, 100 }, { 11, 90 }, { 11, 94 }, { 11, 98 }, { 11, 102 },
                   { 13, 92 }, { 13, 96 }, { 13, 100 }, { 8, 88 }, { 10, 88 }, { 12, 88 }, { 8, 104 }, { 10, 104 }, { 12, 104 } }
local RU_SPAWN = { { 186, 90 }, { 186, 94 }, { 186, 98 }, { 186, 102 }, { 184, 92 }, { 184, 96 }, { 184, 100 }, { 182, 90 }, { 182, 94 }, { 182, 98 }, { 182, 102 },
                   { 180, 92 }, { 180, 96 }, { 180, 100 }, { 185, 88 }, { 183, 88 }, { 181, 88 }, { 185, 104 }, { 183, 104 }, { 181, 104 } }
for _, s in ipairs(US_SPAWN) do s[2] = s[2] + 29 end
for _, s in ipairs(RU_SPAWN) do s[1], s[2] = s[1] + 58, s[2] + 29 end
-- Conquest objectives A-D: A opens as US, D as RU, B and C start open.
FLAGS = {
  { id = "A", cx = 78, cz = 126, owner = "us", cap = 0, capTeam = nil },
  { id = "B", cx = 126, cz = 78, owner = nil, cap = 0, capTeam = nil },
  { id = "C", cx = 126, cz = 174, owner = nil, cap = 0, capTeam = nil },
  { id = "D", cx = 174, cz = 126, owner = "ru", cap = 0, capTeam = nil },
}
-- the flag a team should push: nearest one we do not own yet (defend if all owned)
function flagTarget(team, x, z)
  local best, bw = nil, nil
  for _, f in ipairs(FLAGS) do
    local dx, dz = (f.cx - 0.5) * CELL - x, (f.cz - 0.5) * CELL - z
    local w = dx * dx + dz * dz + ((f.owner == team) and 2500 or 0)
    if not bw or w < bw then bw, best = w, f end
  end
  return best
end
local function cw(c) return (c - 0.5) * CELL end   -- cell index to world centre

local function cellAt(x, z)
  local cx, cz = floor(x / CELL) + 1, floor(z / CELL) + 1
  if cx < 1 or cz < 1 or cx > GW or cz > GH then return "#" end
  return MAPT[cz][cx]
end
local function solidAt(x, z)
  local cx, cz = floor(x / CELL) + 1, floor(z / CELL) + 1
  if cx < 1 or cz < 1 or cx > GW or cz > GH then return true end
  return SOLIDA[cz * GW + cx] == true
end
local function blocked(x, z, r)
  r = r or RADIUS
  return solidAt(x - r, z - r) or solidAt(x + r, z - r) or solidAt(x - r, z + r) or solidAt(x + r, z + r)
end
local function wallPoint(x, y, z)
  if y < groundY(x, z) then return true end
  local e = EXT[cellAt(x, z)]
  if not e then return false end
  for i = 1, #e do
    if y >= e[i][1] and y <= e[i][2] then return true end
  end
  return false
end
-- distance along a unit direction to the first wall or ground, or maxT
local function rayWall(ox, oy, oz, dx, dy, dz, maxT, step)
  local st = step or 0.35
  local t = 0.35
  while t <= maxT do
    if wallPoint(ox + dx * t, oy + dy * t, oz + dz * t) then return t end
    t = t + st
  end
  return maxT
end
local function los(x1, y1, z1, x2, y2, z2)
  local dx, dy, dz = x2 - x1, y2 - y1, z2 - z1
  local d = sqrt(dx * dx + dy * dy + dz * dz)
  if d < 0.5 then return true end
  local lim = d - 0.3
  return rayWall(x1, y1, z1, dx / d, dy / d, dz / d, lim, 0.8) >= lim   -- cells are 2 m, so 0.8 m steps cannot skip a wall
end

local GRID = nil
local function buildGrid()
  GRID = nil
  rebuildSolids()
  if NAVB then
    local okn, en = pcall(NAVB.build)
    if not okn then kb.log("block_front: nav build error: " .. tostring(en)) end
  end
  if not (kb.supports and kb.supports("pathfinding") and kb.path and kb.path.grid) then return end
  local ok, g = pcall(kb.path.grid, { width = GW, height = GH, cell = CELL, x = 0, z = 0 })
  if not ok or not g then return end
  local ok2 = pcall(function()
    g:fill(function(cx, cz, x, z) return SOLIDC[cellAt(x, z)] == true end)
  end)
  if ok2 then GRID = g end
  -- vehicle grid: walls grown by one cell so wide hulls keep clear of them
  VGRID = nil
  local okv, v = pcall(kb.path.grid, { width = GW, height = GH, cell = CELL, x = 0, z = 0 })
  if okv and v and pcall(function()
    v:fill(function(cx, cz, x, z)
      for ox = -CELL, CELL, CELL do
        for oz = -CELL, CELL, CELL do
          if SOLIDC[cellAt(x + ox, z + oz)] == true then return true end
        end
      end
      return false
    end)
  end) then VGRID = v end
end

-- ---------- weapons ----------
local WEAP = {
  { id = "m4", name = "M4A1", mode = "AUTO", dmg = 21, rate = 0.085, mag = 30, reserve = 150, reload = 2.0,
    spread = 0.016, kick = 0.5, range = 110, auto = true, zoomFov = 52 },
  { id = "glock", name = "GLOCK 17", mode = "SEMI", dmg = 28, rate = 0.14, mag = 17, reserve = 68, reload = 1.4,
    spread = 0.010, kick = 0.9, range = 70, auto = false, zoomFov = 58 },
  { id = "sniper", name = "SAVAGE AXIS II", mode = "BOLT", dmg = 110, rate = 1.3, mag = 5, reserve = 20, reload = 2.4,
    spread = 0.05, kick = 2.2, range = 160, auto = false, zoomFov = 16 },
  { id = "rpg", name = "RPG-7", mode = "ROCKET", dmg = 0, rate = 0.8, mag = 1, reserve = 8, reload = 2.8,
    spread = 0.006, kick = 3.0, range = 120, auto = false, zoomFov = 55 },
  { id = "ak74", name = "AK-74", mode = "AUTO", dmg = 24, rate = 0.092, mag = 30, reserve = 150, reload = 2.2,
    spread = 0.018, kick = 0.65, range = 110, auto = true, zoomFov = 52 },
  { id = "stinger", name = "FIM-92 STINGER", mode = "LOCK-ON", dmg = 0, rate = 1.5, mag = 1, reserve = 3, reload = 3.5,
    spread = 0, kick = 2.0, range = 260, auto = false, zoomFov = 40 },
}

-- ---------- state ----------
local W, H = 800, 380
local S = {}                      -- match state
local PL = { team = "us", name = "YOU", isPlayer = true }
local BOTS, GR, FXP = {}, {}, {}
local U = { sx = 0, sy = 0 }
local started = false
local toneBudget = 6
local pushAcc, hudAcc, repathBudget = 0, 0, 0

local US_NAMES = { "ALPHA", "BRAVO", "CHARLIE", "DELTA", "ECHO", "FOXTROT", "GHOST", "HAVOC", "INDIA", "JULIET",
                   "KILO", "LIMA", "MIKE", "NOVEMBER", "OMEGA", "PAPA", "QUEBEC", "ROMEO", "SIERRA", "TANGO",
                   "TITAN", "UNIFORM", "VICTOR", "WHISKEY", "XRAY", "YANKEE", "ZULU", "VIPER", "COBRA", "RAPTOR", "FALCON",
                   "VALKYRIE", "SPARTAN", "NOMAD", "REAPER", "ATLAS", "AEGIS", "APEX", "STRIKER", "SENTINEL", "PHANTOM",
                   "BASTION", "VANGUARD", "CORSAIR", "TEMPEST", "IRONCLAD", "VALIANT", "SABRE", "OUTLAW" }
local RU_NAMES = { "IVAN", "DMITRI", "SERGEI", "BORIS", "NIKOLAI", "ALEKSEI", "VLADIMIR", "YURI", "MIKHAIL", "ANDREI",
                   "PAVEL", "GEORGI", "OLEG", "FEDOR", "IGOR", "VASYLI", "LEV", "MAXIM", "ROMAN", "TIMUR",
                   "DENIS", "GRIGORI", "ARKADY", "MATVEI", "NIKITA", "RUSLAN", "SAVELI", "TARAS", "VENIAMIN", "ZAHAR", "BOGDAN",
                   "ANTON", "ARTEM", "DANIL", "EGOR", "FILIPP", "GENNADI", "GLEB", "ILYA", "KIRILL", "KONSTANTIN",
                   "LEONID", "MARAT", "MIROSLAV", "Mstislav", "ROSTISLAV", "STANISLAV", "STEPAN", "VADIM", "YAROSLAV" }

-- ---------- audio ----------
local function tone(hz, ms, vol, wave)
  pcall(kb.tone, hz, ms, { volume = vol, wave = wave or "sine" })
end
local function sfx(hz, ms, vol, wave, x, z)
  if x then
    local dx, dz = x - PL.x, z - PL.z
    vol = vol / (1 + sqrt(dx * dx + dz * dz) * 0.12)
    if vol < 0.02 then return end
  end
  if toneBudget <= 0 then return end
  toneBudget = toneBudget - 1
  tone(hz, ms, vol, wave)
end
local function haptic(kind) pcall(kb.haptic, kind) end

-- ---------- tank positional SFX ----------
-- Plays audio/<name>.wav through the engine's positional mixer when the files
-- exist (Sound Lab can generate them); otherwise everything falls back to the
-- tone-based sfx above. At most 8 sounds at once: 4 engine loops + 3 one-shots.
TSND = { ok = {}, eng = {}, shots = {} }
function TSND.on()
  if TSND.pos == nil then
    TSND.pos = (kb.supports and kb.supports("positionalAudio")) and true or false
  end
  return TSND.pos == true and TSND.ok["audio/tank_engine.wav"] ~= false
end
function TSND.play(file, x, y, z, opts)
  if TSND.pos == nil then
    TSND.pos = (kb.supports and kb.supports("positionalAudio")) and true or false
  end
  if not TSND.pos or TSND.ok[file] == false then return nil end
  local o = { pos = { x = x, y = y, z = z }, doppler = 1, refDistance = 6, rolloff = 0.6, maxDistance = 120 }
  if opts then for k, v in pairs(opts) do o[k] = v end end
  local ok, id = pcall(kb.playAudio, file, o)
  if not ok or not id then
    TSND.ok[file] = false
    kb.log("block_front: no audio file " .. file)
    return nil
  end
  TSND.ok[file] = true
  return id
end
function TSND.gun(x, y, z, kind)
  -- fake bloom: a big faint halo and a hot core (tank and IFV cannons)
  kb.scene("world", { particles = {
    halo = { pos = { x, y, z }, rate = 0, burst = 2, life = 0.14, speed = 0, size = 2.4,
             color = { 1, 0.6, 0.2, 0.35 }, colorEnd = { 1, 0.4, 0.1, 0 }, shape = "soft", max = 6 },
    core = { pos = { x, y, z }, rate = 0, burst = 5, life = 0.09, speed = { 0.5, 2 }, spread = 180, size = { 0.5, 0.9 },
             color = { 1, 0.95, 0.7, 0.9 }, colorEnd = { 1, 0.7, 0.2, 0 }, shape = "soft", max = 10 } } })
  if (TSND.live or 0) >= 3 then return nil end
  local file = (kind == "leopard2a8") and "audio/leopard_2a8_cannon.wav" or "audio/tank_gun.wav"
  local id = TSND.play(file, x, y, z, { refDistance = 9, rolloff = 0.5, maxDistance = 170 })
  if id then
    local now = (kb.util and kb.util.now and kb.util.now()) or 0
    TSND.shots[#TSND.shots + 1] = { exp = now + 1400 }
  end
  return id
end
function TSND.leopardReload(x, y, z)
  if (TSND.live or 0) >= 3 then return nil end
  local id = TSND.play("audio/leopard_2a8_reload.wav", x, y, z, { refDistance = 5, rolloff = 0.7, maxDistance = 60 })
  if id then
    local now = (kb.util and kb.util.now and kb.util.now()) or 0
    TSND.shots[#TSND.shots + 1] = { exp = now + 400 }
  end
  return id
end
function TSND.boom(x, y, z)
  if (TSND.live or 0) >= 3 then return nil end
  local id = TSND.play("audio/tank_boom.wav", x, y, z, { refDistance = 9, rolloff = 0.5, maxDistance = 170 })
  if id then
    local now = (kb.util and kb.util.now and kb.util.now()) or 0
    TSND.shots[#TSND.shots + 1] = { exp = now + 2200 }
  end
  return id
end
function TSND.update(cx, cy, cz, yaw)
  if TSND.pos ~= true then return end
  pcall(kb.audioListener, { x = cx, y = cy, z = cz, yaw = yaw })
  local now = (kb.util and kb.util.now and kb.util.now()) or 0
  local live = 0
  for i = #TSND.shots, 1, -1 do
    if TSND.shots[i].exp > now then live = live + 1 else table.remove(TSND.shots, i) end
  end
  TSND.live = live
  for _, tk in ipairs(TANKS) do
    local near = tk.alive and (tk.driven or ((PL.x - tk.x) ^ 2 + (PL.z - tk.z) ^ 2) < 4900)
    local id = TSND.eng[tk]
    if near then
      if id then
        pcall(kb.setAudio, id, { pos = { x = tk.x, y = 0.5, z = tk.z } })
      elseif TSND.ok["audio/tank_engine.wav"] ~= false and live < 3 then
        id = TSND.play((tk.kind == "leopard2a8" and TSND.ok["audio/leopard_2a8_engine.wav"] ~= false) and "audio/leopard_2a8_engine.wav" or "audio/tank_engine.wav", tk.x, 0.5, tk.z,
                       { loop = true, doppler = 0, refDistance = 4, rolloff = 0.55, maxDistance = 80 })
        if id then TSND.eng[tk] = id end
      end
    elseif id then
      pcall(kb.setAudio, id, { pos = { x = tk.x, y = -300, z = tk.z } })
    end
  end
end

-- ---------- feed, popups, banners ----------
local function feed(text, color)
  S.feed[#S.feed + 1] = { text = text, t = 0, color = color or "#ffffff" }
  if #S.feed > 5 then table.remove(S.feed, 1) end
end
local function popup(text, color)
  S.pops[#S.pops + 1] = { text = text, t = 0, color = color or "#ffd84a" }
  if #S.pops > 4 then table.remove(S.pops, 1) end
end
local function banner(text, color, secs)
  S.banner = { text = text, color = color or "#ffd84a", t = secs or 3 }
end

-- ---------- fx pool (muzzle flashes, sparks) ----------
local FXN = 14
local fxNext = 1
local function spark(x, y, z, size, color, life)
  local f = FXP[fxNext]
  fxNext = fxNext % FXN + 1
  f.x, f.y, f.z, f.size, f.color, f.life, f.dirty = x, y, z, size or 0.15, color or "#ffd27a", life or 0.12, true
end

-- ---------- damage ----------
local onPlayerHit
local function teamPoints(team, pts)
  S.score[team] = S.score[team] + pts
end

local function killEntity(e, by, head)
  e.alive = false
  e.hp = 0
  if e.mount then dismountTank(e) end
  if e.isPlayer then
    PL.deadT = S.heliReady and 9 or RESPAWN_PL   -- longer, to give time to choose
    S.streak = 0
    PL.killer = by and by.name or "?"
    PL.scoped = false
    S.deaths = S.deaths + 1
  else
    e.respawn = RESPAWN_BOT
    e.fall = 0
    if by and by.isTank then
      local dx, dz = e.x - by.x, e.z - by.z
      local d = sqrt(dx * dx + dz * dz)
      if d < 0.1 then
        local a = rad(by.yaw)
        dx, dz, d = -sin(a), -cos(a), 1
      end
      local spd = clamp(abs(by.sps or 0) + 3, 4, 12)
      e.rvx, e.rvz = dx / d * spd, dz / d * spd
      e.rvy, e.ragy, e.spin, e.rag = 3 + spd * 0.35, 0.06, (random() - 0.5) * 300, true
      PHYS.ragdoll(e)
    end
  end
  if by and by.team ~= e.team then
    teamPoints(by.team, KILL_PTS)
    if by.isPlayer or (by == HELI and HELI.pilot) then
      S.kills = S.kills + 1
      popup(head and "HEADSHOT +150" or "+100", head and "#ff6a3a" or "#ffd84a")
      PL.killMark = 0.35
      haptic("heavy")
    end
    -- streak: bot kills on foot or from your own vehicle in one life (Apache kills do not count)
    if not e.isPlayer and ((by.isPlayer and not PL.fly) or ((by == TANK or by == TANK4) and by.driven)) then
      S.streak = (S.streak or 0) + 1
      if S.streak >= HELI.STREAK and PL.alive and not PL.fly and not HELI.pilot then
        S.streak = 0
        HELI.deploy()
      end
    end
  end
  local who = by and by.name or "?"
  local col = (by and by.team == "us") and "#8fc4ff" or "#ff8a7a"
  feed(who .. (head and "  [HEAD]  " or "  >  ") .. e.name, col)
end

local function hurt(e, dmg, by, head)
  if (S.prep or 0) > 0 then return false end
  if not e.alive or (e.prot or 0) > 0 or S.over or (e.isPlayer and (TANK.driven or TANK4.driven or PL.fly)) then return false end
  e.hp = e.hp - dmg
  e.sinceHit = 0
  if e.isPlayer then onPlayerHit(dmg, by) end
  if e.hp <= 0 then killEntity(e, by, head); return true end
  return false
end

onPlayerHit = function(dmg, by)
  S.hurt = min(1, S.hurt + dmg / 35)
  if by and by.x then
    local dx, dz = by.x - PL.x, by.z - PL.z
    local want = deg(atan(-dx, -dz))
    S.hitDir = angdiff(want, PL.yaw)
    S.hitDirT = 1.2
    S.hitDirCol = nil
  end
  haptic("click")
end

-- ---------- entities ----------
local function spawnCell(team)
  local list = (team == "us") and US_SPAWN or RU_SPAWN
  local c = list[random(#list)]
  return cw(c[1]) + (random() - 0.5) * 0.8, cw(c[2]) + (random() - 0.5) * 0.8
end

local function flagNear(x, z)
  local best, bd = nil, 1e18
  for _, f in ipairs(FLAGS) do
    local dx, dz = cw(f.cx) - x, cw(f.cz) - z
    local d2 = dx * dx + dz * dz
    if d2 < bd then bd, best = d2, f end
  end
  return best, sqrt(bd)
end

local function spawnBot(b)
  b.x, b.z = spawnCell(b.team)
  b.y = groundY(b.x, b.z)
  b.yaw = (b.team == "us") and 270 or 90
  b.hp, b.alive, b.prot = 100, true, 1.5
  b.path, b.pi, b.repath = nil, 1, 0
  b.tgt, b.seen, b.lastSeen = nil, 0, 99
  b.burst, b.burstPause, b.fireCd = 0, 0.3, 0
  PHYS.drop(b)
  b.fall, b.moving, b.rag, b.rvx, b.rvz, b.rvy, b.ragy, b.spin = nil, false, nil, nil, nil, nil, nil, nil
  b.stuckT, b.px, b.pz = 0, b.x, b.z
  b.escT = 0
  b.obji = random(#FLAGS)
  b.vis = true
  b.goal, b.via, b.aaT, b.pause, b.noWig, b.sx, b.sz, b.gaitT = nil, nil, nil, 0, 0, 0, 0, 0
end

local function makeBots()
  BOTS = {}
  local ui, ri = 0, 0
  for _, n in ipairs(US_NAMES) do
    ui = ui + 1
    if ui > 16 then break end   -- 32 bots in total: 16 per side
    BOTS[#BOTS + 1] = { id = #BOTS + 1, team = "us", name = n, rpg = ui % 4 == 3, aa = ui % 8 == 2 }
  end
  for _, n in ipairs(RU_NAMES) do
    ri = ri + 1
    if ri > 16 then break end
    BOTS[#BOTS + 1] = { id = #BOTS + 1, team = "ru", name = n, rpg = ri % 4 == 3, aa = ri % 8 == 2 }
  end
  for _, b in ipairs(BOTS) do
    b.ob = { "bt" .. b.id .. "body", "bt" .. b.id .. "legl", "bt" .. b.id .. "legr", "bt" .. b.id .. "gun" }
    b.speed = BOT_SPEED * (0.9 + random() * 0.2)
    b.alive = false
    b.respawn = 0.2 + random() * 1.5
    b.scanT = random() * 0.3
    b.strafe, b.strafeT, b.step = 0, 0, random() * 6
    b.lastSeen, b.seen = 99, 0
    b.burst, b.burstPause, b.fireCd = 0, 0, 0
    b.x, b.z, b.yaw = -100, -100, 0
    b.vis = true                 -- so the first push hides last match's soldier
    b.rpgCd = 6 + random() * 6
    b.obji = random(#FLAGS)
  end
end

local function giveAmmo()
  PL.ammo, PL.res = {}, {}
  for i, w in ipairs(WEAP) do PL.ammo[i], PL.res[i] = w.mag, w.reserve end
  PL.gren = 3
  if DEPLOY then DEPLOY.give() end
end

local function respawnPlayer()
  PL.x, PL.z = spawnCell("us")
  PL.y = groundY(PL.x, PL.z)
  PL.yaw, PL.pitch = 270, 0
  PL.hp, PL.alive, PL.prot = 100, true, 2.0
  PL.deadT, PL.reload, PL.scoped = 0, 0, false
  PL.cool, PL.camY = 0, (PL.y or 0) + EYE_H
  PL.mount, PL.fly = nil, nil
  giveAmmo()
end

-- ---------- rockets ----------
local RK = {}
-- particle smoke trails for the Apache salvo (global: the script is at Lua's limit of 200 locals)
RKFX = RKFX or { used = {} }
function RKFX.stop(r)
  local k = r.em
  if not k then return end
  kb.scene("world", { particles = { ["rt" .. k] = { on = false } } })
  RKFX.used[k], r.em = nil, nil
end
function RKFX.start(r, k)
  if not (kb.supports and kb.supports("particles3d")) then return end
  if RKFX.used[k] then RKFX.used[k].em = nil end
  RKFX.used[k], r.em = r, k
  kb.scene("world", { particles = { ["rt" .. k] = {
    on = true, pos = { r.x, r.y, r.z }, rate = 70, life = { 0.5, 0.8 }, speed = { 0.2, 0.8 }, dir = { 0, 1, 0 },
    spread = 180, drag = 1.0, jitter = 0.15, size = { 0.6, 1.7 }, shape = "soft", max = 56,
    color = { 0.78, 0.75, 0.7, 0.7 }, colorEnd = { 0.45, 0.45, 0.45, 0 } } } })
end
local function fireRocket(owner, x, y, z, dx, dy, dz)
  if #RK >= 8 then RKFX.stop(table.remove(RK, 1)) end
  RK[#RK + 1] = { owner = owner, x = x, y = y, z = z, vx = dx * 34, vy = dy * 34, vz = dz * 34, life = 0, trail = 0 }
  sfx(90, 350, 0.4, "noise", x, z)
  sfx(55, 250, 0.25, "square", x, z)
end

-- ---------- tanks: US Leopard 2A8 (player) and RU T-90M (AI crew) ----------
-- (global tables on purpose: this script is at Lua's limit of 200 locals)
TANK = { team = "us", name = "LEOPARD 2A8", isTank = true, x = 40, z = 216, X0 = 40, Z0 = 216, yaw = 270, tur = 270,
         hp = 260, alive = true, cd = 4, respawn = 0, scan = 0,
         HX = 3.9, HZ = 1.95, HH = 3.8, MAXHP = 260, RESPAWN = 40, CAMY = 3.7, MZ = 7.0, MY = 2.1,
         CAP = 4, SEATS = { { -3.0, -0.9, 1.72 }, { -3.0, 0.9, 1.72 }, { -2.0, -0.9, 1.72 }, { -2.0, 0.9, 1.72 } } }
-- the T-90M shares every TANK method through the metatable; ai = true keeps the player out
TANK2 = setmetatable({ team = "ru", name = "T-90M", isTank = true, ai = true, driven = false,
                       x = 344, z = 216, X0 = 344, Z0 = 216, YAW0 = 90, yaw = 90, tur = 90,
                       hp = 260, alive = true, cd = 4, respawn = 0, scan = 0, MZ = 6.2, MY = 2.0,
                       HX = 3.9, HZ = 1.95, HH = 3.8, MAXHP = 260, RESPAWN = 45 }, { __index = TANK })
TANK3 = setmetatable({ team = "us", name = "LEOPARD 2A8", isTank = true, ai = true, driven = false,
                       x = 40, z = 168, X0 = 40, Z0 = 168, YAW0 = 270, yaw = 270, tur = 270,
                       hp = 260, alive = true, cd = 4, respawn = 0, scan = 0,
                       HX = 3.9, HZ = 1.95, HH = 3.8, MAXHP = 260, RESPAWN = 45 }, { __index = TANK })
-- the IFV: player AND AI can drive it (US only); autocannon instead of a 120 mm gun
TANK4 = setmetatable({ team = "us", name = "M2A3 BRADLEY", isTank = true, ai = true, ifv = true, driven = false,
                       x = 20, z = 180, X0 = 20, Z0 = 180, YAW0 = 270, yaw = 270, tur = 270,
                       hp = 200, alive = true, cd = 4, respawn = 0, scan = 0,
                       HX = 3.3, HZ = 1.7, HH = 3.0, MAXHP = 200, RESPAWN = 40,
                       CAP = 10, SEATS = { { 0.1, -0.72, 0.8 }, { 0.1, 0.72, 0.8 }, { -0.58, -0.72, 0.8 }, { -0.58, 0.72, 0.8 },
                                           { -1.26, -0.72, 0.8 }, { -1.26, 0.72, 0.8 }, { -1.94, -0.72, 0.8 }, { -1.94, 0.72, 0.8 },
                                           { -2.62, -0.72, 0.8 }, { -2.62, 0.72, 0.8 } },
                       MZ = 2.85, MY = 2.68, FCD = 1.4, TOPSP = 8.5, REVSP = 4.5, TURN = 70, CAMY = 3.2,
                       AISP = 7.5, AISP2 = 5, AITURN = 40 }, { __index = TANK })
-- RU IFV, AI crew only (no ifv flag: that one drives the Bradley ramp code)
TANK5 = setmetatable({ team = "ru", name = "KURGANETS-25", isTank = true, ai = true, driven = false,
                       x = 470, X0 = 470, z = 238, Z0 = 238, YAW0 = 90, yaw = 90, tur = 90,
                       hp = 200, alive = true, cd = 4, respawn = 0, scan = 0, MZ = 3.8, MY = 2.35, FCD = 5,
                       HX = 3.5, HZ = 1.75, HH = 3.0, MAXHP = 200, RESPAWN = 45,
                       AISP = 7.5, AISP2 = 5, AITURN = 40 }, { __index = TANK })
-- RU T-80U main battle tank, AI crew
TANK6 = setmetatable({ team = "ru", name = "T-80U", isTank = true, ai = true, driven = false,
                       x = 450, X0 = 450, z = 196, Z0 = 196, YAW0 = 90, yaw = 90, tur = 90,
                       hp = 270, alive = true, cd = 4, respawn = 0, scan = 0, MZ = 6.4, MY = 2.05,
                       HX = 3.9, HZ = 1.95, HH = 3.8, MAXHP = 270, RESPAWN = 45 }, { __index = TANK })
-- US Leopard 2A7HU, AI crew (US side only)
TANK7 = setmetatable({ team = "us", name = "LEOPARD 2A7HU", isTank = true, ai = true, driven = false,
                       x = 40, X0 = 40, z = 190, Z0 = 190, YAW0 = 270, yaw = 270, tur = 270,
                       hp = 260, alive = true, cd = 4, respawn = 0, scan = 0,
                       HX = 3.9, HZ = 1.95, HH = 3.8, MAXHP = 260, RESPAWN = 45 }, { __index = TANK })
TANKS = { TANK, TANK2, TANK3, TANK4, TANK5, TANK6, TANK7 }
TANK.z, TANK.Z0 = 274, 274
TANK2.x, TANK2.X0, TANK2.z, TANK2.Z0 = 460, 460, 274, 274
TANK3.z, TANK3.Z0 = 226, 226
TANK4.x, TANK4.X0, TANK4.z, TANK4.Z0 = 30, 30, 238, 238
function TANK4:canDrive()
  if not (PL.alive and self.alive) or S.over then return false end
  if self.driven then return true end
  local dx, dz = PL.x - self.x, PL.z - self.z
  return dx * dx + dz * dz < 64
end
function drivableTank()
  if PL.mount then return nil end
  if TANK:canDrive() then return TANK end
  if TANK4:canDrive() then return TANK4 end
  return nil
end
function TANK:loc(x, z)
  local a = rad(self.yaw)
  local dx, dz = x - self.x, z - self.z
  return -sin(a) * dx - cos(a) * dz, cos(a) * dx - sin(a) * dz
end
function TANK:blocks(x, z, r)
  local u, v = self:loc(x, z)
  return self.alive and abs(u) < self.HX + r and abs(v) < self.HZ + r
end
function TANK.anyBlocks(x, z, r)
  for _, tk in ipairs(TANKS) do
    local dx, dz = tk.x - x, tk.z - z
    if dx * dx + dz * dz < 121 and tk:blocks(x, z, r) then return tk end
  end
  return nil
end
function TANK:inside(x, y, z)
  local u, v = self:loc(x, z)
  return self.alive and y > (self.y or 0) and y < (self.y or 0) + self.HH and abs(u) < self.HX and abs(v) < self.HZ
end
function TANK.nearestEnemy(team, x, z)
  local best, bd = nil, 1e18
  for _, tk in ipairs(TANKS) do
    if tk.alive and tk.team ~= team then
      local dx, dz = tk.x - x, tk.z - z
      local d2 = dx * dx + dz * dz
      if d2 < bd then best, bd = tk, d2 end
    end
  end
  return best
end
function TANK:reset()
  self.x, self.z, self.yaw = self.X0, self.Z0, self.YAW0 or 270
  self.y = groundY(self.x, self.z)
  self.hp, self.alive, self.tur, self.cd, self.respawn, self.tgt = self.MAXHP, true, self.yaw, 4, 0, nil
  if BANANA and BANANA.st then BANANA.st[self] = nil end
  self.driven = false
  self.pax = {}
  self.path, self.pi, self.pathT, self.stk, self.px, self.pz = nil, 1, 0, 0, self.x, self.z
  PHYS.tankUp(self)
end

-- ---------- riders: infantry on the hulls (IFV carries 10, MBT 4) ----------
-- Global on purpose: this script sits at Lua's limit of 200 locals.
function rideTarget()
  local best, bd = nil, 30.25
  for _, tk in ipairs(TANKS) do
    if tk.alive and tk.team == PL.team and tk.pax and #tk.pax < (tk.CAP or 0) then
      local d = (tk.x - PL.x) ^ 2 + (tk.z - PL.z) ^ 2
      if d < bd then best, bd = tk, d end
    end
  end
  return best
end

function mountTank(e, tk)
  if e.mount == tk then return true end
  if not (tk.alive and tk.pax and #tk.pax < (tk.CAP or 0)) then return false end
  if e.mount then dismountTank(e) end
  tk.pax[#tk.pax + 1] = e
  e.seat, e.mount = #tk.pax, tk
  e.x, e.z = tk.x, tk.z
  tk.doorT = 1.6
  if e.isPlayer then PL.scoped = false; if tk.ifv then PL.yaw, PL.pitch = (tk.yaw + 180) % 360, 0 end else kb.log("block_front: " .. tostring(e.name) .. " mounted " .. tk.name .. " (" .. #tk.pax .. "/" .. (tk.CAP or 0) .. ")") end
  return true
end

function dismountTank(e)
  local tk = e.mount
  if not tk then return end
  for i, p in ipairs(tk.pax) do
    if p == e then table.remove(tk.pax, i) break end
  end
  for j, p in ipairs(tk.pax) do p.seat = j end
  e.mount, e.seat = nil, nil
  local a = rad(tk.yaw)
  local fx, fz, rx, rz = -sin(a), -cos(a), cos(a), -sin(a)
  local spots = { { 0, 3.4 }, { 0, -3.4 }, { 4.2, 0 }, { -4.2, 0 } }
  if tk.ifv then table.insert(spots, 1, { -5.0, 0 }); tk.doorT = 1.6 end
  for _, s in ipairs(spots) do
    local x, z = tk.x + fx * s[1] + rx * s[2], tk.z + fz * s[1] + rz * s[2]
    if not blocked(x, z) then e.x, e.z = x, z; return end
  end
  e.x, e.z = tk.x + rx * 4.2, tk.z + rz * 4.2
end

function dropAll(tk)
  for i = #tk.pax, 1, -1 do dismountTank(tk.pax[i]) end
end

-- ---------- AI ----------
local function botGoal(b)
  -- spread over the objectives, keep pushing after captures, sometimes hunt
  local f = FLAGS[b.obji]
  if f and f.owner == b.team and random() < 0.75 then f = nil end
  if not f then
    local wsum, acc = 0, {}
    for i, ff in ipairs(FLAGS) do
      local dx, dz = cw(ff.cx) - b.x, cw(ff.cz) - b.z
      wsum = wsum + ((ff.owner == b.team) and 0.1 or (10000 / (dx * dx + dz * dz + 400)))
      acc[i] = wsum
    end
    local r = random() * wsum
    for i, a in ipairs(acc) do
      if r <= a then b.obji, f = i, FLAGS[i] break end
    end
  end
  if random() < 0.18 then
    local best, bd = nil, 2500
    for _, e in ipairs(BOTS) do
      if e.alive and e.team ~= b.team then
        local dx, dz = e.x - b.x, e.z - b.z
        local d2 = dx * dx + dz * dz
        if d2 < bd then best, bd = e, d2 end
      end
    end
    if best then
      local hx, hz = best.x + (random() * 8 - 4), best.z + (random() * 8 - 4)
      if not blocked(hx, hz, 0.35) then return hx, hz end
    end
  end
  local zx, zz = cw(f.cx), cw(f.cz)
  for _ = 1, 10 do
    local ox, oz = (random() * 2 - 1) * FLAG_R * 0.85, (random() * 2 - 1) * FLAG_R * 0.85
    if not blocked(zx + ox, zz + oz, 0.35) then return zx + ox, zz + oz end
  end
  return zx, zz
end

local function botRepath(b)
  BRAIN.repath(b, botGoal, GRID)
end

local function botMove(b, mx, mz, dt)
  local nx, nz = b.x + mx * dt, b.z + mz * dt
  local moved = false
  local inside = TANK.anyBlocks(b.x, b.z, 0.3)   -- a bot already in a hull box may walk out of it
  local function free(x, z)
    if blocked(x, z, 0.3) then return false end
    local tk = TANK.anyBlocks(x, z, 0.3)
    return not tk or tk == inside
  end
  if free(nx, b.z) then b.x = nx; moved = true end
  if free(b.x, nz) then b.z = nz; moved = true end
  return moved
end

local function botFindTarget(b)
  -- nearest two enemies inside the cone, then at most two LOS raycasts per scan
  local b1, b2, d1, d2 = nil, nil, 1e9, 1e9
  local a = rad(b.yaw)
  local fx, fz = -sin(a), -cos(a)
  for _, e in ipairs(BOTS) do
    if e.alive and e.team ~= b.team and (e.prot or 0) <= 0 and not e.mount then
      local dx, dz = e.x - b.x, e.z - b.z
      local dd = dx * dx + dz * dz
      if dd < 2500 then
        local d = sqrt(dd)
        local dot = (fx * dx + fz * dz) / max(d, 0.01)
        if d < 9 or dot > 0.35 then
          if dd < d1 then b2, d2 = b1, d1; b1, d1 = e, dd
          elseif dd < d2 then b2, d2 = e, dd end
        end
      end
    end
  end
  if PL.alive and PL.team ~= b.team and (PL.prot or 0) <= 0 and not PL.mount and not PL.fly then
    local dx, dz = PL.x - b.x, PL.z - b.z
    local dd = dx * dx + dz * dz
    if dd < 2500 then
      local d = sqrt(dd)
      local dot = (fx * dx + fz * dz) / max(d, 0.01)
      if d < 9 or dot > 0.35 then
        if dd < d1 then b2, d2 = b1, d1; b1, d1 = PL, dd
        elseif dd < d2 then b2, d2 = PL, dd end
      end
    end
  end
  if b1 and los(b.x, (b.y or 0) + 1.55, b.z, b1.x, (b1.y or 0) + 1.2, b1.z) then return b1, sqrt(d1) end
  if b2 and los(b.x, (b.y or 0) + 1.55, b.z, b2.x, (b2.y or 0) + 1.2, b2.z) then return b2, sqrt(d2) end
  return nil, 0
end

local function botShoot(b, t, d)
  local a = rad(b.yaw)
  spark(b.x - sin(a) * 1.05 + cos(a) * 0.1, (b.y or 0) + 1.28, b.z - cos(a) * 1.05 - sin(a) * 0.1, 0.18, "#ffe08a", 0.06)
  sfx(200, 40, 0.20, "noise", b.x, b.z)
  local chance = clamp(BOT_ACC + 0.14 - d * 0.012, 0.04, 0.6)
  if t.isPlayer then
    chance = chance * 0.85
    if PL.moving then chance = chance * 0.8 end
  end
  if random() < chance then
    local head = random() < 0.07
    local dmg = t.isPlayer and 7 or 9
    hurt(t, head and dmg * 2 or dmg, b, head)
  elseif t.isPlayer and d < 40 then
    sfx(1900 + random() * 500, 25, 0.07, "sine")
  end
end

local function botUpdate(b, dt)
  if not b.alive then
    b.respawn = b.respawn - dt
    if b.fall then b.fall = b.fall + dt end
    if b.pbody then
    elseif b.rag then
      b.ragy = b.ragy + b.rvy * dt
      b.rvy = b.rvy - 22 * dt
      if b.ragy <= 0 then
        b.ragy = 0
        if b.rvy < -4 then b.rvy = -b.rvy * 0.35 else b.rvy = 0 end
        b.spin = nil
      end
      local nx, nz = b.x + b.rvx * dt, b.z + b.rvz * dt
      if not blocked(nx, nz, 0.3) then b.x, b.z = nx, nz end
      local f = clamp(1 - (b.ragy > 0.02 and 0.5 or 5) * dt, 0, 1)
      b.rvx, b.rvz = b.rvx * f, b.rvz * f
    end
    if b.respawn <= 0 and not S.over then spawnBot(b) end
    return
  end
  if b.mount then
    local tk = b.mount
    b.yaw, b.x, b.z, b.y = tk.yaw, tk.x, tk.z, tk.y or groundY(tk.x, tk.z)
    if not tk.alive then dismountTank(b) return end
    b.scanT = b.scanT - dt
    if b.scanT <= 0 then
      b.scanT = 0.35 + random() * 0.15
      local t, d = botFindTarget(b)
      if t then
        dismountTank(b)
        b.tgt, b.tdist, b.seen, b.lastSeen = t, d, 0, 0
      end
    end
    return
  end
  b.y = groundY(b.x, b.z)
  b.prot = max(0, (b.prot or 0) - dt)
  b.lastSeen = b.lastSeen + dt
  b.repath = (b.repath or 0) - dt
  b.sinceHit = (b.sinceHit or 9) + dt
  if b.sinceHit > 6 and b.hp < 100 then b.hp = min(100, b.hp + 12 * dt) end

  b.scanT = b.scanT - dt
  if b.scanT <= 0 then
    b.scanT = 0.35 + random() * 0.15
    local t, d = botFindTarget(b)
    if t then
      if b.tgt ~= t then b.seen = 0 end
      b.tgt, b.tdist = t, d
      b.lastSeen = 0
    end
    BRAIN.sep(b, BOTS)
  end
  if AA.botTick(b, dt) then b.moving = false; return end

  -- rocket carriers also hunt the nearest enemy tank
  if b.rpg then
    local tk = TANK.nearestEnemy(b.team, b.x, b.z)
    if tk then
      b.tkCd = (b.tkCd or (3 + random() * 4)) - dt
      if b.tkCd <= 0 then
        local dx, dz = tk.x - b.x, tk.z - b.z
        local d = sqrt(dx * dx + dz * dz)
        if d > 9 and d < 55 and los(b.x, (b.y or 0) + 1.5, b.z, tk.x, (tk.y or 0) + 1.6, tk.z) then
          b.yaw = deg(atan(-dx, -dz)) % 360
          local ey = (tk.y or 0) - (b.y or 0) + 0.1 + 0.5 * (d / 34) ^ 2
          local len = sqrt(d * d + ey * ey)
          fireRocket(b, b.x, (b.y or 0) + 1.5, b.z, dx / len, ey / len, dz / len)
          b.tkCd = 9 + random() * 5
          b.rpgCd = max(b.rpgCd or 0, 3)
          b.fireCd = 0.8
        else
          b.tkCd = 1.5
        end
      end
    end
  end

  local engaged = b.tgt and b.tgt.alive and b.lastSeen < 1.5
  if not engaged then
    b.mT = (b.mT or 1) - dt
    if b.mT <= 0 then
      b.mT = 0.7
      for _, tk in ipairs(TANKS) do
        if tk.alive and tk.team == b.team and tk.pax and #tk.pax < (tk.CAP or 0)
           and abs(tk.sps or 0) > 1 and (tk.x - b.x) ^ 2 + (tk.z - b.z) ^ 2 < 36 then
          if mountTank(b, tk) then b.tgt, b.seen, b.lastSeen = nil, 0, 99 end
          break
        end
      end
    end
  end
  local mx, mz, spd = 0, 0, 0
  if engaged then
    local t = b.tgt
    local dx, dz = t.x - b.x, t.z - b.z
    local d = sqrt(dx * dx + dz * dz)
    b.tdist = d
    local want = deg(atan(-dx, -dz))
    local diff = angdiff(want, b.yaw)
    b.yaw = (b.yaw + clamp(diff, -230 * dt, 230 * dt)) % 360
    if b.lastSeen < 0.5 then b.seen = b.seen + dt end
    -- movement while fighting
    b.strafeT = b.strafeT - dt
    if b.strafeT <= 0 then
      b.strafeT = 0.3 + random() * 1.4
      local pick = { -1, -1, 0, 1, 1 }
      b.strafe = pick[random(#pick)] * (0.6 + random() * 0.8)
      b.push = (random() < 0.3) and (random() * 1.2 - 0.4) or 0
    end
    local fwd = b.push or 0
    if d > 26 then fwd = 0.7 elseif d < 6 then fwd = -0.5 end
    local a = rad(b.yaw)
    local fx, fz, rx, rz = -sin(a), -cos(a), cos(a), -sin(a)
    mx = fx * fwd + rx * b.strafe * 0.8
    mz = fz * fwd + rz * b.strafe * 0.8
    spd = b.speed * 0.7
    -- rocket carrier
    b.rpgCd = (b.rpgCd or 8) - dt
    if b.rpg and b.rpgCd <= 0 and b.lastSeen < 0.5 and b.seen > BOT_REACT and abs(diff) < 10 and d > 9 then
      local ex, ey, ez = t.x - b.x + random() * 2 - 1, (t.y or 0) - (b.y or 0) - 0.3, t.z - b.z + random() * 2 - 1
      local len = sqrt(ex * ex + ey * ey + ez * ez)
      fireRocket(b, b.x, (b.y or 0) + 1.5, b.z, ex / len, ey / len, ez / len)
      b.rpgCd = 12 + random() * 6
      b.fireCd = 0.8
    end
    -- shooting
    b.burstPause = b.burstPause - dt
    b.fireCd = b.fireCd - dt
    if b.lastSeen < 0.5 and b.seen > BOT_REACT * (0.7 + random() * 0.6) and abs(diff) < 14 and b.fireCd <= 0 then
      if b.burst <= 0 and b.burstPause <= 0 then b.burst = 3 + floor(random() * 4) end
      if b.burst > 0 then
        b.burst = b.burst - 1
        b.fireCd = 0.1
        botShoot(b, t, d)
        if b.burst <= 0 then b.burstPause = 0.35 + random() * 0.7 end
      end
    end
  else
    b.seen = 0
    if (not b.path or b.repath <= 0) and repathBudget > 0 then
      repathBudget = repathBudget - 1
      botRepath(b)
    end
    local wp = b.path and b.path[b.pi]
    if wp then
      local wx, wz = wp[1] or wp.x, wp[2] or wp.z
      local dx, dz = wx - b.x, wz - b.z
      local d = sqrt(dx * dx + dz * dz)
      if d < 1.4 then
        b.pi = b.pi + 1
      else
        mx, mz, spd = BRAIN.steer(b, dx / d, dz / d, d, dt, blocked)
        if spd > 0 then
          local want = deg(atan(-mx, -mz))
          b.yaw = (b.yaw + clamp(angdiff(want, b.yaw), -300 * dt, 300 * dt)) % 360
        end
      end
    else
      b.path = nil
      b.repath = min(b.repath, 0.2)
    end
  end

  if not engaged and (b.escT or 0) > 0 then
    b.escT = b.escT - dt
    mx, mz, spd = b.escX, b.escZ, b.speed
    b.yaw = deg(atan(-mx, -mz)) % 360
  end

  b.moving = spd > 0 and (mx ~= 0 or mz ~= 0)
  if spd > 0 and (mx ~= 0 or mz ~= 0) then
    local moved = botMove(b, mx * spd, mz * spd, dt)
    b.step = b.step + spd * dt * 2.2
    -- stuck check
    b.stuckT = b.stuckT + dt
    if b.stuckT > 1.5 then
      local ddx, ddz = b.x - b.px, b.z - b.pz
      if ddx * ddx + ddz * ddz < 0.25 and not engaged then
        b.repath = 0; b.path, b.goal, b.noWig = nil, nil, 2
        -- walk to an open side first, or the new path hits the same obstacle
        for _ = 1, 8 do
          local a = random() * 6.283
          local ex, ez = cos(a), sin(a)
          local px, pz = b.x + ex * 1.5, b.z + ez * 1.5
          if not blocked(px, pz, 0.3) and not TANK.anyBlocks(px, pz, 0.3) then
            b.escT, b.escX, b.escZ = 0.9, ex, ez
            break
          end
        end
      end
      b.px, b.pz, b.stuckT = b.x, b.z, 0
    end
    if not moved then b.repath = min(b.repath, 0.3) end
  end
end

-- ---------- player weapons ----------
local function weapon() return WEAP[PL.wi] end

local function startReload()
  local w = weapon()
  if PL.reload > 0 or PL.ammo[PL.wi] >= w.mag or PL.res[PL.wi] <= 0 or not PL.alive then return end
  PL.reload = w.reload
  PL.scoped = false
  tone(700, 30, 0.08, "square")
end

local function finishReload()
  local w = weapon()
  local need = w.mag - PL.ammo[PL.wi]
  local take = min(need, PL.res[PL.wi])
  PL.ammo[PL.wi] = PL.ammo[PL.wi] + take
  PL.res[PL.wi] = PL.res[PL.wi] - take
  tone(500, 40, 0.08, "square")
end

local function switchWeapon()
  if not PL.alive then return end
  PL.wi = DEPLOY.nextWeapon()
  PL.reload, PL.scoped, PL.cool = 0, false, 0.3
  tone(420, 30, 0.07, "square")
end

local function playerShoot()
  local w = weapon()
  if w.id == "stinger" then AA.playerFire(); return end
  PL.ammo[PL.wi] = PL.ammo[PL.wi] - 1
  PL.cool = w.rate
  local sp = w.spread
  if w.id == "sniper" then sp = PL.scoped and 0.0015 or 0.06
  elseif PL.scoped then sp = sp * 0.5 end
  if PL.moving then sp = sp * 1.6 end
  local ya = rad(PL.yaw) + (random() * 2 - 1) * sp
  local pa = rad(PL.pitch) + (random() * 2 - 1) * sp
  local cp = cos(pa)
  local dx, dy, dz = -sin(ya) * cp, sin(pa), -cos(ya) * cp
  local ox, oy, oz = PL.x, (PL.y or 0) + EYE_H, PL.z
  if w.id == "rpg" then
    fireRocket(PL, ox, oy, oz, dx, dy, dz)
    PL.pitch = clamp(PL.pitch + w.kick, -80, 80)
    PL.recoil = 1
    S.shake = max(S.shake, 0.3)
    haptic("heavy")
    if PL.res[PL.wi] > 0 then startReload() end
    return
  end
  local wallT = rayWall(ox, oy, oz, dx, dy, dz, w.range)
  for _, tk in ipairs(TANKS) do
    if tk.alive then
      local t0, t1 = 0.0, wallT
      local function slab(o, d, lo, hi)
        if abs(d) < 1e-6 then return o >= lo and o <= hi end
        local a, b = (lo - o) / d, (hi - o) / d
        if a > b then a, b = b, a end
        if a > t0 then t0 = a end
        if b < t1 then t1 = b end
        return t0 <= t1
      end
      local ou, ov = tk:loc(ox, oz)
      local ta = rad(tk.yaw)
      local du, dv = -sin(ta) * dx - cos(ta) * dz, cos(ta) * dx - sin(ta) * dz
      if slab(ou, du, -tk.HX, tk.HX) and slab(ov, dv, -tk.HZ, tk.HZ) then
        local py = oy + dy * t0
        if py > (tk.y or 0) and py < (tk.y or 0) + tk.HH then wallT = t0 end
      end
    end
  end
  local best, bt, bhead = nil, wallT, false
  local hd2 = dx * dx + dz * dz
  if hd2 > 1e-6 then
    for _, e in ipairs(BOTS) do
      if e.alive and e.team ~= PL.team and (e.prot or 0) <= 0 and not e.mount then
        local rx, rz = e.x - ox, e.z - oz
        local t = (rx * dx + rz * dz) / hd2
        if t > 0.5 and t < bt then
          local py = oy + dy * t
          local hx, hz = ox + dx * t - e.x, oz + dz * t - e.z
          if hx * hx + hz * hz < 0.2025 and py > (e.y or 0) and py < (e.y or 0) + 1.93 then
            best, bt, bhead = e, t, py > (e.y or 0) + 1.55
          end
        end
      end
    end
  end
  -- recoil
  PL.pitch = clamp(PL.pitch + w.kick * (PL.scoped and 0.5 or 1), -80, 80)
  PL.yaw = (PL.yaw + (random() * 2 - 1) * w.kick * 0.3) % 360
  PL.recoil = 1
  -- sound and flash
  if MODS.sel[w.id] and MODS.sel[w.id].muzzle == 2 then tone(160, 30, 0.08, "noise")
  elseif w.id == "m4" or w.id == "ak74" then tone(210, 45, 0.22, "noise"); tone(95, 60, 0.16, "square")
  elseif w.id == "glock" then tone(300, 40, 0.20, "noise"); tone(140, 50, 0.12, "square")
  else tone(120, 160, 0.32, "noise"); tone(60, 200, 0.24, "square") end
  if best then
    local dmg = w.dmg * ((bhead and w.id ~= "sniper") and 2 or 1)
    spark(ox + dx * bt, oy + dy * bt, oz + dz * bt, 0.2, "#ff5a3a", 0.12)
    PL.hitMark = 0.18
    local dead = hurt(best, dmg, PL, bhead)
    if dead then PL.hitMarkKill = true else PL.hitMarkKill = false; tone(1500, 20, 0.07, "sine") end
  elseif wallT < w.range then
    spark(ox + dx * (wallT - 0.1), oy + dy * (wallT - 0.1), oz + dz * (wallT - 0.1), 0.16, "#e3dcc8", 0.15)
  end
  if PL.ammo[PL.wi] <= 0 and PL.res[PL.wi] > 0 then startReload() end
  if w.id == "sniper" then PL.scoped = PL.scoped end
end

local blastMap                     -- set in the destruction section

local function explode(g)
  S.boom = { x = g.x, y = max(g.y, 0.4), z = g.z, t = 0, big = g.arty and 2.6 or 1 }
  local R = g.arty and 8.0 or (g.ifv and 4.0 or (g.rocket and 6.0 or 7.5))
  sfx(70, 500, 0.5, "noise", g.x, g.z)
  sfx(45, 600, 0.4, "square", g.x, g.z)
  local dxp, dzp = PL.x - g.x, PL.z - g.z
  local dp = sqrt(dxp * dxp + dzp * dzp)
  S.shake = max(S.shake, clamp(1 - dp / 24, 0, 1) * 0.8)
  local function hit(e)
    if not e.alive or e.mount or (e.isPlayer and PL.fly) then return end
    local dx, dz = e.x - g.x, e.z - g.z
    local d = sqrt(dx * dx + dz * dz)
    if d < R and los(g.x, max(g.y, 0.4), g.z, e.x, (e.y or 0) + 1.0, e.z) then
      local dmg = (g.ifv and 110 or (g.heli and 90) or (g.rocket and 180 or 150)) * (1 - d / R)
      if e.team == g.owner.team and e ~= g.owner then dmg = dmg * 0.4 end
      if e.isPlayer and g.owner ~= PL then dmg = dmg * 0.6 end
      hurt(e, dmg, g.owner, false)
      if e.isPlayer then S.flash = max(S.flash, clamp(1 - d / R, 0, 1) * 0.7) end
    end
  end
  for _, e in ipairs(BOTS) do hit(e) end
  hit(PL)
  if g.rocket then
    for _, tk in ipairs(TANKS) do
      if tk.alive and g.owner ~= tk and g.skip ~= tk then
        local gu, gv = tk:loc(g.x, g.z)
        local ddx, ddz = gu - clamp(gu, -tk.HX, tk.HX), gv - clamp(gv, -tk.HZ, tk.HZ)
        if sqrt(ddx * ddx + ddz * ddz) < 1.6 and g.y < tk.HH + 1.0 then
          local td = (g.owner.team == tk.team) and 14 or 34
          if g.ifv then td = (g.owner.team == tk.team) and 4 or 12 end
          if g.heli then td = (g.owner.team == tk.team) and 5 or ((g.owner == HELI and HELI.pilot) and 30 or 12) end   -- four per salvo
          if g.arty then td = (g.owner.team == tk.team) and 8 or 20 end
          tk:hit(td, g.owner)
        end
      end
    end
  end
  if g.arty then ARTY.wave(g) end
  if g.rocket and TOWER then TOWER.hit(g) end
  if blastMap then blastMap(g.hx or g.x, g.hz or g.z, g.rocket, g.arty and 5) end
end

local function updateRockets(dt)
  for i = #RK, 1, -1 do
    local r = RK[i]
    r.life = r.life + dt
    r.vy = r.vy - 1.0 * dt
    local steps = max(1, math.ceil(34 * dt / 0.35))
    local h = dt / steps
    local boom, nx, ny, nz = false, r.x, r.y, r.z
    for _ = 1, steps do
      nx, ny, nz = r.x + r.vx * h, r.y + r.vy * h, r.z + r.vz * h
      boom = wallPoint(nx, ny, nz)
      if not boom then
        local function near(e)
          if e ~= r.owner and e.alive and e.team ~= r.owner.team then
            local dx, dz = e.x - nx, e.z - nz
            if dx * dx + dz * dz < 0.3 and ny > (e.y or 0) and ny < (e.y or 0) + 1.95 then boom = true end
          end
        end
        for _, e in ipairs(BOTS) do near(e) end
        near(PL)
        for _, tk in ipairs(TANKS) do
          if r.owner ~= tk and r.skip ~= tk and tk:inside(nx, ny, nz) then boom = true end
        end
      end
      if boom then break end
      r.x, r.y, r.z = nx, ny, nz
    end
    if r.em then kb.scene("world", { particles = { ["rt" .. r.em] = { pos = { r.x, r.y, r.z } } } }) end
    if boom or r.life > 3 then
      RKFX.stop(r)
      table.remove(RK, i)
      explode({ x = r.x, y = r.y, z = r.z, hx = nx, hz = nz, owner = r.owner, rocket = true, ifv = r.ifv, tank = r.tank, heli = r.heli, skip = r.skip })
      if boom and r.tank then
        local ok, err = pcall(SCORCH.hit, r.x, r.y, r.z, nx, ny, nz, r.vx, r.vz)
        if not ok and not SCORCH.warned then SCORCH.warned = true; kb.log("block_front: scorch " .. tostring(err)) end
      end
    else
      r.trail = r.trail - dt
      if r.trail <= 0 and r.life > 0.08 and not r.em and (TANK_TRAIL or not (r.tank or r.ifv)) then
        r.trail = 0.05
        spark(r.x, r.y, r.z, 0.2, "#cfcac0", 0.25)
      end
    end
  end
end

-- ---------- bananaking: Trophy-style active protection on the Leopard 2A8 (v2: animated, with a 3D interceptor) ----------
-- global table: the script is at Lua's limit of 200 locals
-- Two radar panels (each with a sweeping scan bar) and two launchers sit on the turret. When an enemy rocket is flying at the
-- tank the launchers swing round to it, a beam shows the lock (cyan = can fire, red = cannot), an interceptor missile flies out
-- of the launcher and blows the rocket up in the air (no damage). 4 interceptors, 1.1 s between shots, 1 comes back every 10 s.
BANANA = { RANGE = 26, MIN = 3, MISS = 4.6, CD = 1.1, MAX = 4, REGEN = 10, SPEED = 95, SLEW = 900, LOCK = 0.08, LIFE = 1.2,
           st = {}, LIST = { [TANK] = true, [TANK3] = true },
           POS = { { -1.62, 2.62, -0.6 }, { 1.62, 2.62, -0.6 } },    -- launcher 1 = left, 2 = right (turret space)
           PAN = { { -1.9, 2.3, -1.4 }, { 1.9, 2.3, -1.4 } },        -- radar panels
           LED = { { -1.99, 2.3, -1.85 }, { 1.99, 2.3, -1.85 } } }   -- status lights
function BANANA.state(tk)
  local s = BANANA.st[tk]
  if not s then
    local t0 = tk.tur or 0
    s = { ammo = BANANA.MAX, cd = 0, regen = 0, flash = 0, scan = random() * 6, lockT = 0, side = 1, fl = 0, puff = 0,
          ly = { t0, t0 }, lp = { 0, 0 }, mz = { 0, 0 }, rec = { 0, 0 }, pid = (tk == TANK) and "bkp1" or "bkp2" }
    BANANA.st[tk] = s
  end
  return s
end
-- a point in turret space (x right, y up, z back) to the world, with the hull pitch and roll and the turret turn
function BANANA.at(tk, lx, ly, lz)
  local p, r, a = rad(tk.pit or 0), rad(tk.rol or 0), rad(tk.tur or 0)
  local cp, sp, cr, sr, ca, sa = cos(p), sin(p), cos(r), sin(r), cos(a), sin(a)
  local x1, y1 = lx * cr - ly * sr, lx * sr + ly * cr
  local y2, z2 = y1 * cp - lz * sp, y1 * sp + lz * cp
  return tk.x + x1 * ca + z2 * sa, (tk.y or 0) + (tk.susB or 0) + y2, tk.z - x1 * sa + z2 * ca
end
function BANANA.emit(id, p)
  if kb.supports and kb.supports("particles3d") then pcall(kb.scene, "world", { particles = { [id] = p } }) end
end
function BANANA.index(r)
  for i = 1, #RK do if RK[i] == r then return i end end
end
function BANANA.sideOf(tk, r)   -- 1 = left launcher, 2 = right launcher
  local a = rad(tk.tur or 0)
  return ((r.x - tk.x) * cos(a) - (r.z - tk.z) * sin(a)) >= 0 and 2 or 1
end
function BANANA.claimed(r)   -- another BANANAKING already tracks this rocket
  local a = r.aps
  return a ~= nil and BANANA.st[a] ~= nil and BANANA.st[a].lock == r
end
-- a hostile rocket that flies at the tank and would pass within MISS metres of it
function BANANA.threat(tk)
  local tx, ty, tz = tk.x, (tk.y or 0) + 2.2, tk.z
  local R2, M2, N2 = BANANA.RANGE * BANANA.RANGE, BANANA.MISS * BANANA.MISS, BANANA.MIN * BANANA.MIN
  for i = #RK, 1, -1 do
    local r = RK[i]
    if not r.tank and r.owner and r.owner ~= tk and r.owner.team ~= tk.team and not BANANA.claimed(r) then
      local dx, dy, dz = r.x - tx, r.y - ty, r.z - tz
      local d2 = dx * dx + dy * dy + dz * dz
      if d2 < R2 and d2 > N2 then
        local v2 = r.vx * r.vx + r.vy * r.vy + r.vz * r.vz
        local dv = dx * r.vx + dy * r.vy + dz * r.vz
        if dv < 0 and v2 > 1 and d2 - dv * dv / v2 < M2 then return r end
      end
    end
  end
end
function BANANA.valid(tk, r)   -- still in the air and still flying at the tank
  if not BANANA.index(r) then return false end
  local dx, dy, dz = r.x - tk.x, r.y - ((tk.y or 0) + 2.2), r.z - tk.z
  return dx * r.vx + dy * r.vy + dz * r.vz < 0
end
function BANANA.drop(s)   -- forget the tracked rocket and any interceptor in flight
  if s.lock then s.lock.aps = nil end
  s.lock, s.msl, s.lockT = nil, nil, 0
end
-- the player's tank: a feed line (with the clock direction of the threat) and the red-to-cyan arrow on the HUD
function BANANA.alert(tk, s, r)
  if tk ~= TANK then return end
  local dx, dz = r.x - tk.x, r.z - tk.z
  local want = deg(atan(-dx, -dz))
  local hr = floor(12 - angdiff(want, tk.tur or 0) / 30 + 0.5) % 12
  if hr == 0 then hr = 12 end
  if s.ammo > 0 then
    feed("BANANAKING: THREAT " .. hr .. " O'CLOCK", "#ffd84a")
  else
    feed("BANANAKING: THREAT " .. hr .. " O'CLOCK - EMPTY", "#ff6b5a")
  end
  if tk.driven or PL.mount == tk then
    S.hitDir, S.hitDirT, S.hitDirCol = angdiff(want, PL.yaw), 1.0, s.ammo > 0 and "#59c8ff" or "#ff6b5a"
  end
  sfx(1800, 90, 0.18, "square")
end
function BANANA.fire(tk, s, r)
  local k = s.side
  local P = BANANA.POS[k]
  local px, py, pz = BANANA.at(tk, P[1], P[2], P[3])
  local cp = cos(rad(s.lp[k]))
  local ux, uy, uz = -sin(rad(s.ly[k])) * cp, sin(rad(s.lp[k])), -cos(rad(s.ly[k])) * cp
  s.msl = { x = px + ux * 0.5, y = py + uy * 0.5, z = pz + uz * 0.5, ux = ux, uy = uy, uz = uz, t = 0, r = r, k = k }
  s.ammo, s.cd, s.flash = s.ammo - 1, BANANA.CD, 0.35
  s.mz[k], s.rec[k] = 1, 1
  spark(px + ux * 0.6, py + uy * 0.6, pz + uz * 0.6, 0.5, "#ffe9a8", 0.1)
  sfx(260, 160, 0.35, "noise", px, pz)
  sfx(1500, 220, 0.25, "square", px, pz)
end
function BANANA.fizzle(tk, s, m)   -- the rocket is gone already or the interceptor ran out of time
  if m.r then m.r.aps = nil end
  s.msl, s.lock = nil, nil
  spark(m.x, m.y, m.z, 0.4, "#ffb43a", 0.15)
  sfx(500, 90, 0.2, "noise", m.x, m.z)
end
function BANANA.hit(tk, s, m, r, ri)
  RKFX.stop(r)
  table.remove(RK, ri)
  s.msl, s.lock = nil, nil
  s.fl, s.fx, s.fy, s.fz = 1, r.x, r.y, r.z
  for _ = 1, 6 do
    spark(r.x + random() * 1.6 - 0.8, r.y + random() * 1.2 - 0.6, r.z + random() * 1.6 - 0.8, 0.4,
          random() < 0.5 and "#ffd27a" or "#ffffff", 0.2)
  end
  BANANA.emit(s.pid, { on = true, pos = { r.x, r.y, r.z }, rate = 220, life = { 0.4, 0.9 }, speed = { 1, 4 }, dir = { 0, 1, 0 },
    spread = 180, drag = 1.2, jitter = 0.15, size = { 0.5, 1.5 }, shape = "soft", max = 40,
    color = { 0.95, 0.85, 0.6, 0.9 }, colorEnd = { 0.35, 0.35, 0.35, 0 } })
  s.puff = 0.1
  S.boom = { x = r.x, y = max(r.y, 0.6), z = r.z, t = 0, big = 0.55 }
  sfx(210, 140, 0.5, "noise", r.x, r.z)
  sfx(1100, 70, 0.3, "square", r.x, r.z)
  if tk == TANK then
    S.shake = max(S.shake, 0.25)
    if s.ammo > 0 then
      feed("BANANAKING: rocket shot down (" .. s.ammo .. "/" .. BANANA.MAX .. ")", "#7dffa0")
    else
      feed("BANANAKING: EMPTY", "#ff6b5a")
    end
    banner("BANANAKING: INTERCEPTED", "#7dffa0", 1.2)
  end
end
function BANANA.update(dt)
  for tk in pairs(BANANA.LIST) do
    local s = BANANA.state(tk)
    if not tk.alive then
      BANANA.drop(s)
      s.ammo, s.cd, s.regen, s.flash, s.fl, s.puff = BANANA.MAX, 0, 0, 0, 0, 0
      s.mz[1], s.mz[2], s.rec[1], s.rec[2] = 0, 0, 0, 0
    else
      s.scan = s.scan + dt * (s.lock and 10 or 3.2)
      s.cd, s.flash, s.fl = max(0, s.cd - dt), max(0, s.flash - dt), max(0, s.fl - dt * 5)
      for k = 1, 2 do
        s.mz[k] = max(0, s.mz[k] - dt * 9)
        s.rec[k] = max(0, s.rec[k] - dt * 2.2)
      end
      if s.puff > 0 then
        s.puff = s.puff - dt
        if s.puff <= 0 then BANANA.emit(s.pid, { on = false }) end
      end
      if s.ammo < BANANA.MAX then
        s.regen = s.regen + dt
        if s.regen >= BANANA.REGEN then s.regen, s.ammo = 0, s.ammo + 1 end
      end
      -- track the rocket (the launchers follow it even when no shot can be taken)
      local r = s.lock
      if r and not s.msl and not BANANA.valid(tk, r) then r.aps = nil; r, s.lock = nil, nil end
      if not r and #RK > 0 then
        r = BANANA.threat(tk)
        if r then
          s.lock, s.lockT, r.aps = r, 0, tk
          s.side = BANANA.sideOf(tk, r)
          BANANA.alert(tk, s, r)
        end
      end
      if r then
        s.lockT = s.lockT + dt
        if not s.msl then s.side = BANANA.sideOf(tk, r) end
        if not s.msl and s.cd <= 0 and s.ammo > 0 and s.lockT >= BANANA.LOCK then BANANA.fire(tk, s, r) end
      end
      -- launchers: swing to the rocket, or sweep slowly outward while idle
      for k = 1, 2 do
        local P = BANANA.POS[k]
        local ox, oy, oz = BANANA.at(tk, P[1], P[2], P[3])
        local wy, wp, rate
        if r then
          local dx, dy, dz = r.x - ox, r.y - oy, r.z - oz
          wy, wp, rate = deg(atan(-dx, -dz)), deg(atan(dy, sqrt(dx * dx + dz * dz))), BANANA.SLEW
        else
          wy, wp, rate = (tk.tur or 0) + (k == 1 and -40 or 40) + sin(s.scan * 0.4) * 14, 14, 160
        end
        s.ly[k] = s.ly[k] + clamp(angdiff(wy, s.ly[k]), -rate * dt, rate * dt)
        s.lp[k] = s.lp[k] + clamp(wp - s.lp[k], -rate * dt, rate * dt)
      end
      -- the interceptor: steers at where the rocket will be, blows it up when close
      local m = s.msl
      if m then
        local rk = m.r
        local ri = BANANA.index(rk)
        m.t = m.t + dt
        if not ri or m.t > BANANA.LIFE then
          BANANA.fizzle(tk, s, m)
        else
          local sp = BANANA.SPEED
          local tx, ty, tz = rk.x, rk.y, rk.z
          for _ = 1, 2 do
            local tt = sqrt((tx - m.x) ^ 2 + (ty - m.y) ^ 2 + (tz - m.z) ^ 2) / sp
            tx, ty, tz = rk.x + rk.vx * tt, rk.y + rk.vy * tt, rk.z + rk.vz * tt
          end
          local dx, dy, dz = tx - m.x, ty - m.y, tz - m.z
          local d = sqrt(dx * dx + dy * dy + dz * dz) + 1e-6
          local kt = min(1, dt * 16)
          local ux, uy, uz = m.ux + (dx / d - m.ux) * kt, m.uy + (dy / d - m.uy) * kt, m.uz + (dz / d - m.uz) * kt
          local ul = sqrt(ux * ux + uy * uy + uz * uz) + 1e-6
          m.ux, m.uy, m.uz = ux / ul, uy / ul, uz / ul
          local step = sp * dt
          local dr = sqrt((rk.x - m.x) ^ 2 + (rk.y - m.y) ^ 2 + (rk.z - m.z) ^ 2)
          if dr <= max(1.8, step * 1.1) then
            BANANA.hit(tk, s, m, rk, ri)
          else
            m.x, m.y, m.z = m.x + m.ux * step, m.y + m.uy * step, m.z + m.uz * step
            if random() < dt * 30 then spark(m.x - m.ux * 0.6, m.y - m.uy * 0.6, m.z - m.uz * 0.6, 0.18, "#ffd9a0", 0.12) end
          end
        end
      end
    end
  end
end
-- every frame: radar panels with a scan bar and a status light (green ready, amber cooling, blue firing, red empty),
-- the two launchers, the interceptor with its flame, the lock beam and the intercept flash
function BANANA.push(tk, n)
  local s = BANANA.state(tk)
  local alive = tk.alive and true or false
  local pit, tur, rol = tk.pit, tk.tur, tk.rol
  local ready = s.ammo > 0 and s.cd <= 0
  local led = s.flash > 0 and "#59c8ff" or (s.ammo > 0 and (s.cd > 0 and "#ffb020" or "#39ff6a") or "#ff3b30")
  local scanCol = s.lock and (ready and "#ff9a2a" or "#ff3b30") or "#59c8ff"
  for k = 1, 2 do
    local id = "bk_" .. n .. (k == 1 and "l" or "r")
    local P, L, Q = BANANA.PAN[k], BANANA.LED[k], BANANA.POS[k]
    local x, y, z = BANANA.at(tk, P[1], P[2], P[3])
    SC.vis(id, alive)
    SC.set(id, x, y, z, pit, tur, rol)
    x, y, z = BANANA.at(tk, L[1], L[2], L[3])
    SC.vis(id .. "_led", alive)
    SC.set(id .. "_led", x, y, z, pit, tur, rol)
    SC.mat(id .. "_led", led, true)
    x, y, z = BANANA.at(tk, P[1] * 1.05, P[2] + sin(s.scan + k * 1.7) * 0.22, P[3])
    SC.vis(id .. "_sc", alive)
    SC.set(id .. "_sc", x, y, z, pit, tur, rol)
    SC.mat(id .. "_sc", scanCol, true)
    -- launcher: housing + dark face plate that kicks back when it fires, and the muzzle flash
    local cx, cy, cz = BANANA.at(tk, Q[1], Q[2], Q[3])
    local lyw, lpt = s.ly[k], s.lp[k]
    local cp = cos(rad(lpt))
    local ux, uy, uz = -sin(rad(lyw)) * cp, sin(rad(lpt)), -cos(rad(lyw)) * cp
    local hid, fid, mid = "bk_" .. n .. "_h" .. k, "bk_" .. n .. "_f" .. k, "bk_" .. n .. "_mz" .. k
    SC.vis(hid, alive)
    SC.set(hid, cx, cy, cz, lpt, lyw, 0)
    local off = 0.27 - s.rec[k] * 0.07
    SC.vis(fid, alive)
    SC.set(fid, cx + ux * off, cy + uy * off, cz + uz * off, lpt, lyw, 0)
    local mz = s.mz[k]
    SC.vis(mid, alive and mz > 0)
    if mz > 0 then
      local f = 0.25 + mz * 0.55
      SC.set(mid, cx + ux * 0.55, cy + uy * 0.55, cz + uz * 0.55, nil, nil, nil, f, f, f)
    end
  end
  -- lock beam from the launcher on the threat's side to the rocket
  local bm, r = "bk_" .. n .. "_bm", s.lock
  if alive and r then
    local Q = BANANA.POS[s.side]
    local ox, oy, oz = BANANA.at(tk, Q[1], Q[2], Q[3])
    local dx, dy, dz = r.x - ox, r.y - oy, r.z - oz
    local len = sqrt(dx * dx + dy * dy + dz * dz)
    SC.vis(bm, true)
    SC.set(bm, ox + dx * 0.5, oy + dy * 0.5, oz + dz * 0.5, deg(atan(dy, sqrt(dx * dx + dz * dz))), deg(atan(-dx, -dz)), 0,
           0.04, 0.04, max(len, 0.1))
    SC.mat(bm, (s.msl or ready) and "#59e0ff" or "#ff3b30", true)
  else
    SC.vis(bm, false)
  end
  -- the interceptor missile and its flame
  local m, mid, mf = s.msl, "bk_" .. n .. "_m", "bk_" .. n .. "_mf"
  SC.vis(mid, alive and m ~= nil)
  SC.vis(mf, alive and m ~= nil)
  if m then
    SC.set(mid, m.x, m.y, m.z, deg(atan(m.uy, sqrt(m.ux * m.ux + m.uz * m.uz))), deg(atan(-m.ux, -m.uz)), (m.t * 900) % 360, 0.8, 0.8, 0.8)
    local f = 0.25 + random() * 0.2
    SC.set(mf, m.x - m.ux * 0.5, m.y - m.uy * 0.5, m.z - m.uz * 0.5, nil, nil, nil, f, f, f)
  end
  -- intercept flash: grows and fades to orange in 0.2 s
  local fl = "bk_" .. n .. "_fl"
  SC.vis(fl, alive and s.fl > 0)
  if s.fl > 0 then
    local f = 0.6 + (1 - s.fl) * 3.4
    SC.set(fl, s.fx, s.fy, s.fz, nil, nil, nil, f, f, f)
    SC.mat(fl, s.fl > 0.5 and "#fff2c0" or "#ff9a2a", true)
  end
end

-- ---------- artillery ----------
-- global table: the script is at Lua's limit of 200 locals
ARTY = { BOT_CD = 300, PL_CD = 60, DELAY = 3.5, R = 13,
         LINES = 4, ROW = 5, GAP = 6, STEP = 8, LINE_T = 3.0, HIT_T = 0.4 }
function ARTY.reset()
  ARTY.t, ARTY.plAt, ARTY.scan, ARTY.gap, ARTY.sm, ARTY.live = 0, 0, 0, 0, 0, {}
  ARTY.botAt = { us = 60, ru = 150 }   -- one battery per team, staggered
end
ARTY.reset()

function ARTY.call(owner, x, z)
  -- creeping barrage: lines across the fire direction, each STEP further from the caller
  local fx, fz = x - owner.x, z - owner.z
  local d = sqrt(fx * fx + fz * fz)
  if d < 1 then fx, fz = 0, -1 else fx, fz = fx / d, fz / d end
  local rx, rz = -fz, fx
  local shots = {}
  local start = (owner == PL) and 0 or -8   -- bots start short so the line walks onto the target
  local function add(at, fwd, side)
    local f, s = fwd + random() * 3 - 1.5, side + random() * 2 - 1
    shots[#shots + 1] = { at = at, x = x + fx * f + rx * s, z = z + fz * f + rz * s }
    return shots[#shots]
  end
  for line = 0, ARTY.LINES - 1 do
    local fwd = start + line * ARTY.STEP
    for i = 0, ARTY.ROW - 1 do   -- right to left
      local sh = add(ARTY.DELAY + line * ARTY.LINE_T + i * ARTY.HIT_T + random() * 0.15,
                     fwd, ((ARTY.ROW - 1) / 2 - i) * ARTY.GAP)
      if i == 0 then sh.cx, sh.cz = x + fx * fwd, z + fz * fwd end   -- may hunt a vehicle
    end
  end
  for i = 0, 2 do   -- finale: three almost at once on the last line
    add(ARTY.DELAY + ARTY.LINES * ARTY.LINE_T + 0.3 + i * 0.1, start + (ARTY.LINES - 1) * ARTY.STEP, (i - 1) * 8)
  end
  ARTY.live[#ARTY.live + 1] = { owner = owner, t = 0, n = 0, shots = shots, i = 1, guns = 0, rum = 0 }
  local us = owner.team == "us"
  feed((us and "US" or "RU") .. " ARTILLERY CALLED", us and "#8fc8ff" or "#ff8a7a")
  kb.log("artillery called by " .. (us and "US" or "RU"))
  local dx, dz = PL.x - x, PL.z - z
  if PL.alive and dx * dx + dz * dz < 1600 then banner("INCOMING ARTILLERY", "#ff5a3a", 3) end
  sfx(1300, 500, 0.2, "sine", x, z)
end

function ARTY.ready()
  return PL.alive and not PL.fly and (S.prep or 0) <= 0 and not S.over and ARTY.t >= ARTY.plAt
end

-- lands where the crosshair points, 70 m ahead if it points at nothing
function ARTY.playerCall()
  if not ARTY.ready() then tone(200, 80, 0.1, "square"); return end
  local a, p = rad(PL.yaw), rad(PL.pitch)
  local dx, dy, dz = -sin(a) * cos(p), sin(p), -cos(a) * cos(p)
  local tx, tz = PL.x - sin(a) * 70, PL.z - cos(a) * 70
  for d = 4, 150, 1.5 do
    local x, y, z = PL.x + dx * d, (PL.y or 0) + 1.6 + dy * d, PL.z + dz * d
    if y <= groundY(x, z) or wallPoint(x, y, z) then tx, tz = x, z; break end
  end
  ARTY.plAt = ARTY.t + ARTY.PL_CD
  ARTY.call(PL, tx, tz)
end

function ARTY.fx(x, y, z, n)
  if not (kb.supports and kb.supports("particles3d")) then spark(x, y + 1, z, 2.5, "#77736d", 1.5); return end
  ARTY.sm = ARTY.sm % 5 + 1
  kb.scene("world", { particles = {
    -- smoke that hangs and stacks into a wall
    ["ak" .. ARTY.sm] = { pos = { x, y + 3, z }, rate = 0, burst = 8, life = 17, speed = { 0.6, 2.2 },
      dir = { 0, 1, 0 }, spread = 45, gravity = -0.08, drag = 0.7, jitter = 3.5, size = { 6, 12 }, spin = { -12, 12 },
      color = { 0.17, 0.14, 0.11, 0.94 }, colorEnd = { 0.32, 0.28, 0.23, 0 }, shape = "soft", max = 40 },
    -- tall dirt column
    ["ad" .. (n % 2 + 1)] = { pos = { x, y, z }, rate = 0, burst = 20, life = { 1.6, 2.4 }, speed = { 18, 30 },
      dir = { 0, 1, 0 }, spread = 18, gravity = 16, drag = 0.4, size = { 1.4, 3.8 },
      color = { 0.24, 0.17, 0.10, 1 }, colorEnd = { 0.30, 0.23, 0.15, 0 }, shape = "soft", max = 40 },
    af = { pos = { x, y + 2.5, z }, rate = 0, burst = 10, life = { 0.35, 0.6 }, speed = { 4, 10 }, spread = 180,
      size = { 4, 9 }, color = { 1, 0.75, 0.3, 0.95 }, colorEnd = { 1, 0.3, 0.03, 0 }, shape = "soft", max = 20 },
    -- dust sheet along the ground
    ag = { pos = { x, y + 0.5, z }, rate = 0, burst = 14, life = { 2, 3.4 }, speed = { 14, 20 },
      dir = { 0, 1, 0 }, spread = 88, drag = 2, size = { 2.5, 6 },
      color = { 0.72, 0.64, 0.50, 0.6 }, colorEnd = { 0.65, 0.58, 0.47, 0 }, shape = "soft", max = 40 } } })
end

-- shockwave: shoves soldiers outward and shakes the camera
function ARTY.wave(g)
  local function push(e)
    if not e.alive or e.mount or (e.isPlayer and (PL.fly or TANK.driven or TANK4.driven)) then return end
    local dx, dz = e.x - g.x, e.z - g.z
    local d = sqrt(dx * dx + dz * dz)
    if d < 14 and d > 0.1 then
      local k = (1 - d / 14) * 1.8 / d
      local nx, nz = e.x + dx * k, e.z + dz * k
      if not blocked(nx, nz, 0.35) then e.x, e.z = nx, nz end
    end
  end
  for _, b in ipairs(BOTS) do push(b) end
  push(PL)
  local dx, dz = PL.x - g.x, PL.z - g.z
  S.shake = max(S.shake, clamp(1 - sqrt(dx * dx + dz * dz) / 75, 0, 1) * 1.7)
end

function ARTY.shell(s, sh)
  s.n = s.n + 1
  local x, z, tank = sh.x, sh.z, nil
  if sh.cx then   -- one shell per line top-attacks an enemy vehicle near that line
    local best = ARTY.R ^ 2
    for _, tk in ipairs(TANKS) do
      local d = (tk.x - sh.cx) ^ 2 + (tk.z - sh.cz) ^ 2
      if tk.alive and tk.team ~= s.owner.team and d < best then best, tank = d, tk end
    end
    if tank then x, z = tank.x, tank.z end
  end
  local y = groundY(x, z) + 0.4
  while y < 14 and wallPoint(x, y, z) do y = y + 1 end
  explode({ x = x, y = y, z = z, owner = s.owner, rocket = true, arty = true })
  if tank then tank:hit(55, s.owner) end
  TSND.boom(x, y, z)
  ARTY.fx(x, y, z, s.n)
end

-- best enemy cluster (vehicle = 3, soldier = 1) with no friendlies within 18 m
function ARTY.pick(team)
  local foes, mates = {}, {}
  local function add(e, w)
    if e.alive then
      local t = (e.team == team) and mates or foes
      t[#t + 1] = { e.x, e.z, w }
    end
  end
  for _, b in ipairs(BOTS) do add(b, 1) end
  add(PL, 1)
  for _, tk in ipairs(TANKS) do add(tk, 3) end
  local bx, bz, best = nil, nil, 2
  for _, c in ipairs(foes) do
    local score, safe = 0, true
    for _, o in ipairs(foes) do
      if (o[1] - c[1]) ^ 2 + (o[2] - c[2]) ^ 2 < 144 then score = score + o[3] end
    end
    if score > best then
      for _, m in ipairs(mates) do
        if (m[1] - c[1]) ^ 2 + (m[2] - c[2]) ^ 2 < 324 then safe = false; break end
      end
      if safe then bx, bz, best = c[1], c[2], score end
    end
  end
  return bx, bz
end

function ARTY.update(dt)
  ARTY.t = ARTY.t + dt
  for i = #ARTY.live, 1, -1 do
    local s = ARTY.live[i]
    s.t = s.t + dt
    if s.guns < 8 and s.t >= s.guns * 0.28 then   -- guns fire before anything lands
      s.guns = s.guns + 1
      tone(48 + random() * 25, 320, 0.4, "noise")
    end
    local sh = s.shots[s.i]
    if not sh then
      kb.log("artillery done, " .. s.n .. " shells")
      table.remove(ARTY.live, i)
    elseif s.t >= sh.at then
      s.i = s.i + 1
      ARTY.shell(s, sh)
      if s.t >= s.rum then s.rum = s.t + 0.6; sfx(34, 900, 0.7, "noise", sh.x, sh.z) end
    end
  end
  ARTY.scan = ARTY.scan - dt
  if ARTY.scan > 0 or (S.prep or 0) > 0 or ARTY.t < ARTY.gap then return end
  ARTY.scan = 3
  for _, team in ipairs({ "us", "ru" }) do
    if ARTY.t >= ARTY.botAt[team] then
      local x, z = ARTY.pick(team)
      local callers = {}
      for _, b in ipairs(BOTS) do
        if b.alive and b.team == team then callers[#callers + 1] = b end
      end
      if x and #callers > 0 then
        ARTY.botAt[team] = ARTY.t + ARTY.BOT_CD
        ARTY.gap = ARTY.t + 30   -- the two sides never start within 30 s
        ARTY.call(callers[floor(random() * #callers) + 1], x, z)
        return
      end
    end
  end
end

local function throwGrenade()
  if not PL.alive or PL.gren <= 0 or PL.throwCd > 0 then return end
  PL.gren = PL.gren - 1
  PL.throwCd = 1.0
  local ya, pa = rad(PL.yaw), rad(PL.pitch)
  local cp = cos(pa)
  local fx, fy, fz = -sin(ya) * cp, sin(pa), -cos(ya) * cp
  GR[#GR + 1] = {
    x = PL.x + fx * 0.6, y = (PL.y or 0) + EYE_H - 0.2 + fy * 0.6, z = PL.z + fz * 0.6,
    vx = fx * 14, vy = fy * 14 + 3.2, vz = fz * 14, fuse = 2.2, owner = PL,
  }
  tone(350, 30, 0.1, "square")
end

local function updateGrenades(dt)
  for i = #GR, 1, -1 do
    local g = GR[i]
    g.vy = g.vy - 15 * dt
    local nx, ny, nz = g.x + g.vx * dt, g.y + g.vy * dt, g.z + g.vz * dt
    if wallPoint(nx, ny, g.z) then g.vx = -g.vx * 0.35; nx = g.x end
    if wallPoint(g.x, ny, nz) then g.vz = -g.vz * 0.35; nz = g.z end
    local gy = groundY(g.x, g.z)
    if ny < gy + 0.15 then
      ny = gy + 0.15
      g.vy = -g.vy * 0.35
      g.vx, g.vz = g.vx * 0.7, g.vz * 0.7
    end
    g.x, g.y, g.z = nx, ny, nz
    g.fuse = g.fuse - dt
    if g.fuse <= 0 then
      table.remove(GR, i)
      explode(g)
    end
  end
end

-- ---------- zone ----------
local function flagsKey()
  local s = {}
  for _, f in ipairs(FLAGS) do s[#s + 1] = f.id .. (f.owner or "-") .. floor((f.cap or 0) / 10) end
  return table.concat(s, "~")
end

local function flagUpdate(dt)
  local counts = {}
  local function count(e)
    if not e.alive then return end
    for _, f in ipairs(FLAGS) do
      local dx, dz = e.x - cw(f.cx), e.z - cw(f.cz)
      if dx * dx + dz * dz < FLAG_R * FLAG_R then
        local key = f.id .. e.team
        counts[key] = (counts[key] or 0) + 1
      end
    end
  end
  for _, b in ipairs(BOTS) do count(b) end
  if not (TANK.driven or TANK4.driven or PL.fly) then count(PL) end
  for _, tk in ipairs(TANKS) do count(tk) end
  for _, f in ipairs(FLAGS) do
    local us, ru = counts[f.id .. "us"] or 0, counts[f.id .. "ru"] or 0
    local team = (us > 0 and ru == 0) and "us" or ((ru > 0 and us == 0) and "ru" or nil)
    if team and f.owner ~= team then
      if f.capTeam ~= team then f.cap, f.capTeam = 0, team end
      f.cap = f.cap + dt * 20 * min(us + ru, 3)
      if f.cap >= 100 then
        f.owner, f.cap, f.capTeam = team, 0, nil
        teamPoints(team, FLAG_CAP)
        banner((team == "us") and ("WE CAPTURED " .. f.id) or ("ENEMY TOOK " .. f.id),
               (team == "us") and "#8fe0ff" or "#ff7a6a", 3)
        sfx((team == "us") and 520 or 200, 350, 0.35, "sine")
        for _, b in ipairs(BOTS) do b.obji = random(#FLAGS); b.path = nil; b.repath = random() * 1.5 end
      end
    elseif not team and f.capTeam and f.cap > 0 then
      f.cap = max(0, f.cap - dt * 6)
    end
  end
  S.flagAcc = S.flagAcc + dt
  if S.flagAcc >= 5 then
    S.flagAcc = S.flagAcc - 5
    local nu, nr = 0, 0
    for _, f in ipairs(FLAGS) do
      if f.owner == "us" then nu = nu + 1 elseif f.owner == "ru" then nr = nr + 1 end
    end
    if nu > 0 then teamPoints("us", nu * FLAG_PTS) end
    if nr > 0 then teamPoints("ru", nr * FLAG_PTS) end
  end
end

-- ---------- scene ----------
local MODELS = { m4 = "models/gun_m4.glb", ak74 = "models/gun_ak74.glb", tube = "models/att_tube.obj",
  box  = { src = "cube",     fit = 1, center = "center" },
  cyl  = { src = "cylinder", fit = 1, center = "center" },
  ball = { src = "sphere",   fit = 1, center = "center" },
  body = "models/bf_body.obj", leg = "models/bf_leg.obj", rifle = "models/bf_rifle.obj",
  sit = "models/bf_sit.obj",
  hands = "models/bf_hands.obj", leg_b = "models/bf_leg_b.obj", leg_ride = "models/bf_leg_ride.obj",
  rpg = "models/bf_rpg3p.obj",
  vm_m4 = "models/bf_vm_m4.obj", vm_glock = "models/bf_vm_glock.obj",
  vm_sniper = "models/bf_vm_sniper.obj",
  leo_hull = "models/leo2a8x_hull.glb", leo_turret = "models/leo2a8x_turret.glb",
  leo7_hull = "models/leo2a7hu_hull.glb", leo7_turret = "models/leo2a7hu_turret.glb",
  t90_hull = "models/t90_hull.obj", t90_turret = "models/t90_turret.glb",
  t80u_hull = "models/t80u_hull.glb", t80u_turret = "models/t80u_turret.glb",
  ifv_hull = "models/bradley_hull.glb", ifv_turret = "models/bradley_turret.glb", ifv_ramp = "models/bradley_ramp.glb",
  kurg_hull = "models/kurg_hull.glb", kurg_turret = "models/kurg_turret.glb",
  wc_house = "models/wc_house.obj", wc_block = "models/wc_block.obj", wc_tower = "models/wc_tower.obj",
  ds_rock = "models/ds_rock.obj", ds_wall = "models/ds_wall.obj", ds_bush = "models/ds_bush.obj", ds_palm = "models/ds_palm.obj", desert_land = "terrain/desert.json",
  wc_car = "models/wc_car.obj", wc_barrier = "models/wc_barrier.obj", wc_hog = "models/wc_hog.obj",
  wc_rubble = "models/wc_rubble.obj",
  apache = "models/apache_v2.glb",   -- nose is -Z, the same as the flight direction: no rotate
  apache_rotor = "models/apache_v2_rotor.glb", apache_tail = "models/apache_v2_tail.glb",
  ka52 = "models/ka52_hull.glb", ka52_rotor = "models/ka52_rotor.glb",
  stinger = "models/stinger.glb", aam = "models/stinger_missile.glb",
}

-- beta 75 render test: model key -> shader file. Set BFR.on = false to switch it all off.
-- (a global on purpose: this file is at Lua's limit of 200 locals)
BFR = { on = true, toon = "shaders/toon.frag", pbr = "shaders/pbr_lite.frag", env = "textures/sky.jpg" }
BFR.map = {
  leo_hull = BFR.pbr, leo_turret = BFR.pbr, leo7_hull = BFR.toon, leo7_turret = BFR.toon,
  ifv_hull = BFR.toon, ifv_turret = BFR.toon, ifv_ramp = BFR.toon,
  t90_hull = BFR.pbr, t90_turret = BFR.pbr, t80u_hull = BFR.pbr, t80u_turret = BFR.pbr,
  kurg_hull = BFR.pbr, kurg_turret = BFR.pbr,
  wc_house = BFR.toon, wc_block = BFR.toon, wc_tower = BFR.toon,
}

local function obj(id, model, x, y, z, sx, sy, sz, color, extra)
  local m = { color = color }
  if extra then for k, v in pairs(extra) do m[k] = v end end
  if BFR.on and m.shader == nil and BFR.map[model] then m.shader = BFR.map[model] end
  if m.shader == BFR.pbr and m.envMap == nil then m.envMap = BFR.env end
  return { id = id, model = model, pos = { x, y, z }, scale = { sx, sy, sz }, material = m }
end

local STATIC = nil
local CELLOBJ, ROOFOBJ, ORIG, PEND = {}, {}, {}, {}
local NRUB, NDEB, NSMK = 30, 24, 6
local RUB = {}
local function buildStatic()
  local t = {}
  local function add(o) t[#t + 1] = o; return o end
  local WX, WZ = GW * CELL, GH * CELL

  if not MAPW.on then
    add(obj("ground", "box", WX / 2, -0.1, WZ / 2, WX + 40, 0.2, WZ + 40, "#7b8a62"))
    -- roads: the old town streets, shifted 60 m into the middle, now run to the map edge
    add(obj("road_h1", "box", WX / 2, 0.015, 89, WX, 0.03, 6, "#4f5359"))
    add(obj("road_h2", "box", WX / 2, 0.015, 115, WX, 0.03, 6, "#4f5359"))
    add(obj("road_v1", "box", 89, 0.017, WZ / 2, 6, 0.03, WZ, "#4f5359"))
    add(obj("road_v2", "box", 111, 0.017, WZ / 2, 6, 0.03, WZ, "#4f5359"))

    -- fields and base aprons (flat colour patches), then rock and ridge blocks
    for i, g in ipairs(GPATCH) do
      local gw, gd = (g[3] - g[1] + 1) * CELL, (g[4] - g[2] + 1) * CELL
      add(obj("gp" .. i, "box", (g[1] - 1) * CELL + gw / 2, 0.008, (g[2] - 1) * CELL + gd / 2, gw, 0.016, gd, g[5]))
    end
    for i, r in ipairs(ROCKS) do
      local rw, rd = (r[3] - r[1] + 1) * CELL, (r[4] - r[2] + 1) * CELL
      add(obj("rock" .. i, "box", (r[1] - 1) * CELL + rw / 2, 3.25, (r[2] - 1) * CELL + rd / 2, rw, 6.5, rd, r[5],
        { specular = 0.04, shininess = 6 }))
    end

    -- border walls: four long boxes
    add(obj("bd_n", "box", WX / 2, 4, CELL / 2, WX, 8, CELL, "#3b4047"))
    add(obj("bd_s", "box", WX / 2, 4, WZ - CELL / 2, WX, 8, CELL, "#3b4047"))
    add(obj("bd_w", "box", CELL / 2, 4, WZ / 2, CELL, 8, WZ, "#3b4047"))
    add(obj("bd_e", "box", WX - CELL / 2, 4, WZ / 2, CELL, 8, WZ, "#3b4047"))
  end

  CELLOBJ, ROOFOBJ, ORIG, RUB = {}, {}, {}, {}
  if not MAPW.on then
    local n = 0
    for z = 2, GH - 1 do
      for x = 2, GW - 1 do
        local c = MAPT[z][x]
        local px, pz = cw(x), cw(z)
        local base = CELLCOL[z][x] or "#9a9a9a"
        local k = 0.88 + (((x * 7 + z * 13 + x * z * 3) % 11) / 11) * 0.24
        local list = {}
        local function cell(o) add(o); list[#list + 1] = o; ORIG[o.id] = o.material.color end
        if c == "#" then
          n = n + 1
          cell(obj("w" .. n, "box", px, 3.0, pz, CELL, 6.0, CELL, shade(base, k), { specular = 0.04, shininess = 6 }))
        elseif c == "W" then
          n = n + 1
          cell(obj("ws" .. n, "box", px, 0.5, pz, CELL, 1.0, CELL, shade(base, k), { specular = 0.04, shininess = 6 }))
          cell(obj("wl" .. n, "box", px, 4.2, pz, CELL, 3.6, CELL, shade(base, k), { specular = 0.04, shininess = 6 }))
        elseif c == "c" then
          n = n + 1
          cell(obj("cr" .. n, "box", px, 0.6, pz, 1.7, 1.2, 1.7, shade("#8a6a3b", k)))
        elseif c == "b" then
          n = n + 1
          cell(obj("bar" .. n, "box", px, 0.5, pz, 2.0, 1.0, 1.6, shade("#8d9094", k)))
        elseif c == "T" then
          n = n + 1
          cell(obj("tr" .. n, "box", px, 1.2, pz, 0.45, 2.4, 0.45, "#5b4630"))
          cell(obj("tc" .. n, "box", px, 3.1, pz, 1.9, 1.8, 1.9, shade("#3f6b3a", k)))
          cell(obj("tt" .. n, "box", px, 4.3, pz, 1.2, 1.0, 1.2, shade("#4a7d43", k)))
        elseif c == "u" then
          n = n + 1
          cell(obj("bu" .. n, "box", px, 0.45, pz, 1.4, 0.9, 1.4, shade("#4a7030", k), { specular = 0.03, shininess = 4 }))
        elseif c == "g" then
          n = n + 1
          cell(obj("gt" .. n, "box", px, 0.14, pz, 0.9, 0.28, 0.9, CELLCOL[z][x] or "#5d7a34"))
        end
        if #list > 0 then CELLOBJ[z * GW + x] = list end
      end
    end

    -- roofs
    for i, r in ipairs(ROOFS) do
      local x0, z0, x1, z1 = r[1], r[2], r[3], r[4]
      local w, d = (x1 - x0 + 1) * CELL, (z1 - z0 + 1) * CELL
      ROOFOBJ[i] = add(obj("roof" .. i, "box", (x0 - 1) * CELL + w / 2, 6.2, (z0 - 1) * CELL + d / 2, w + 0.3, 0.4, d + 0.3, shade(r[5], 0.62)))
    end
  else
    for _, o in ipairs(MAPW.objs) do
      add(o)
      ORIG[o.id] = o.material and o.material.color
    end
    for key, list in pairs(MAPW.cell) do CELLOBJ[key] = list end
    for i, o in pairs(MAPW.roof) do ROOFOBJ[i] = o end
  end

  local function hidden(o) o.visible = false; return add(o) end
  -- rubble, debris, smoke, rockets
  for i = 1, NRUB do RUB[i] = hidden(obj("rub" .. i, "box", 0, -50, 0, 1, 1, 1, "#777777")) end
  for i = 1, NDEB do hidden(obj("deb" .. i, "box", 0, -50, 0, 0.3, 0.3, 0.3, "#999999")) end
  for i = 1, NSMK do hidden(obj("smk" .. i, "ball", 0, -50, 0, 1, 1, 1, "#8f8b86")) end
  TOWER.build(hidden, obj)   -- skyscraper wreckage pools
  for i = 1, 8 do
    hidden(obj("rk" .. i, "cyl", 0, -50, 0, 1, 1, 1))
    hidden(obj("rkf" .. i, "ball", 0, -50, 0, 0.5, 0.5, 0.5, "#ff9a2a", { unlit = true }))
  end
  -- black scorch stains left by MBT shells (flat discs, recycled oldest first)
  SCORCH = SCORCH or {}
  SCORCH.obj = {}
  for i = 1, 24 do
    SCORCH.obj[i] = hidden(obj("scorch" .. i, "cyl", 0, -50, 0, 1, 0.02, 1, "#050505", { specular = 0, shininess = 1, doubleSided = true }))
  end

  -- US Apache (AI only): body, main rotor, tail rotor and the small blue friendly marker
  hidden(obj("apache", "apache", 0, -80, 0, 1, 1, 1))
  hidden(obj("apache_rotor", "apache_rotor", 0, -80, 0, 1, 1, 1))
  hidden(obj("apache_tail", "apache_tail", 0, -80, 0, 1, 1, 1))
  hidden(obj("apache_dot", "ball", 0, -80, 0, 0.9, 0.9, 0.9, "#2f8bff", { unlit = true }))
  -- RU Ka-52: hull, two counter-rotating rotors and the red enemy marker
  hidden(obj("ka52", "ka52", 0, -80, 0, 1, 1, 1))
  hidden(obj("ka52_rot1", "ka52_rotor", 0, -80, 0, 1, 1, 1))
  hidden(obj("ka52_rot2", "ka52_rotor", 0, -80, 0, 1, 1, 1))
  hidden(obj("ka52_dot", "ball", 0, -80, 0, 0.9, 0.9, 0.9, "#ff3b30", { unlit = true }))
  AA.build(hidden, obj)

  -- objective markers A-D
  for _, f in ipairs(FLAGS) do
    local fgy = groundY(cw(f.cx), cw(f.cz))
    add(obj("flag" .. f.id .. "_disc", "cyl", cw(f.cx), fgy + 0.06, cw(f.cz), FLAG_R * 2, 0.05, FLAG_R * 2, "#ffffff", { unlit = true }))
    add(obj("flag" .. f.id .. "_beam", "cyl", cw(f.cx), fgy + 8, cw(f.cz), 0.5, 16, 0.5, "#ffffff", { unlit = true }))
  end

  -- Leopard 2A8 (US side)
  local th = add(obj("tank_hull", "leo_hull", TANK.x, 0, TANK.z, 1, 1, 1))
  th.rot = { 0, TANK.yaw, 0 }
  local tt = add(obj("tank_turret", "leo_turret", TANK.x, 0, TANK.z, 1, 1, 1))
  tt.rot = { 0, TANK.tur, 0 }

  -- T-90M (RU side, AI-driven)
  local th2 = add(obj("tank2_hull", "t90_hull", TANK2.x, 0, TANK2.z, 1, 1, 1, "#4b5236"))
  th2.rot = { 0, TANK2.yaw, 0 }
  local tt2 = add(obj("tank2_turret", "t90_turret", TANK2.x, 0, TANK2.z, 1, 1, 1))
  tt2.rot = { 0, TANK2.tur, 0 }

  -- T-80U (RU side, AI-driven)
  local th6 = add(obj("tank6_hull", "t80u_hull", TANK6.x, 0, TANK6.z, 1, 1, 1))
  th6.rot = { 0, TANK6.yaw, 0 }
  local tt6 = add(obj("tank6_turret", "t80u_turret", TANK6.x, 0, TANK6.z, 1, 1, 1))
  tt6.rot = { 0, TANK6.tur, 0 }

  -- Leopard 2A8 (US side, AI-driven)
  local th3 = add(obj("tank3_hull", "leo_hull", TANK3.x, 0, TANK3.z, 1, 1, 1))
  th3.rot = { 0, TANK3.yaw, 0 }
  local tt3 = add(obj("tank3_turret", "leo_turret", TANK3.x, 0, TANK3.z, 1, 1, 1))
  tt3.rot = { 0, TANK3.tur, 0 }
  -- bananaking (both Leopard 2A8): per turret cheek a radar panel, status light, scan bar, launcher (housing + face) and muzzle flash;
  -- per tank an interceptor missile with its flame, a lock beam and an intercept flash. All placed every frame by BANANA.push
  for _, nm in ipairs({ "tank", "tank3" }) do
    for _, sd in ipairs({ "l", "r" }) do
      hidden(obj("bk_" .. nm .. sd, "box", 0, -50, 0, 0.16, 0.55, 0.8, "#2a2e31"))
      hidden(obj("bk_" .. nm .. sd .. "_led", "ball", 0, -50, 0, 0.13, 0.13, 0.13, "#39ff6a", { unlit = true }))
      hidden(obj("bk_" .. nm .. sd .. "_sc", "box", 0, -50, 0, 0.02, 0.05, 0.7, "#59c8ff", { unlit = true }))
    end
    for k = 1, 2 do
      hidden(obj("bk_" .. nm .. "_h" .. k, "box", 0, -50, 0, 0.5, 0.4, 0.5, "#3b4230"))
      hidden(obj("bk_" .. nm .. "_f" .. k, "box", 0, -50, 0, 0.4, 0.32, 0.05, "#0d0f10"))
      hidden(obj("bk_" .. nm .. "_mz" .. k, "ball", 0, -50, 0, 0.5, 0.5, 0.5, "#ffe9a8", { unlit = true }))
    end
    hidden(obj("bk_" .. nm .. "_m", "aam", 0, -50, 0, 0.8, 0.8, 0.8))
    hidden(obj("bk_" .. nm .. "_mf", "ball", 0, -50, 0, 0.3, 0.3, 0.3, "#ffb43a", { unlit = true }))
    hidden(obj("bk_" .. nm .. "_bm", "box", 0, -50, 0, 0.04, 0.04, 1, "#59e0ff", { unlit = true }))
    hidden(obj("bk_" .. nm .. "_fl", "ball", 0, -50, 0, 1, 1, 1, "#fff2c0", { unlit = true }))
  end

  -- Leopard 2A7HU (US side only, AI-driven)
  add(obj("tank7_hull", "leo7_hull", TANK7.x, 0, TANK7.z, 1, 1, 1)).rot = { 0, TANK7.yaw, 0 }
  add(obj("tank7_turret", "leo7_turret", TANK7.x, 0, TANK7.z, 1, 1, 1)).rot = { 0, TANK7.tur, 0 }

  -- M2A3 Bradley IFV (US side, player or AI can drive it); the ramp is its own object so it can swing
  add(obj("tank4_ramp", "ifv_ramp", TANK4.x, 0.55, TANK4.z + 3.45, 1, 1, 1))
  local th4 = add(obj("tank4_hull", "ifv_hull", TANK4.x, 0, TANK4.z, 1, 1, 1))
  th4.rot = { 0, TANK4.yaw, 0 }
  local tt4 = add(obj("tank4_turret", "ifv_turret", TANK4.x, 0, TANK4.z, 1, 1, 1))
  tt4.rot = { 0, TANK4.tur, 0 }
  add(obj("tank5_hull", "kurg_hull", TANK5.x, 0, TANK5.z, 1, 1, 1)).rot = { 0, TANK5.yaw, 0 }
  add(obj("tank5_turret", "kurg_turret", TANK5.x, 0, TANK5.z, 1, 1, 1)).rot = { 0, TANK5.tur, 0 }

  -- soldiers (hidden until spawned)
  for _, b in ipairs(BOTS) do
    local skin = (b.team == "ru") and { texture = "models/bf_pal_ru.png" } or nil
    for _, p in ipairs({ { "body", "body" }, { "legl", "leg" }, { "legr", "leg" }, { "gun", "rifle" } }) do
      hidden(obj("bt" .. b.id .. p[1], p[2], 0, -50, 0, 1, 1, 1, nil, skin))
    end
  end

  -- fx pool
  for i = 1, FXN do
    hidden(obj("fx" .. i, "box", 0, -50, 0, 0.15, 0.15, 0.15, "#ffd27a", { unlit = true }))
  end
  -- grenades (up to 3 at once), explosion
  for i = 1, 3 do hidden(obj("gr" .. i, "ball", 0, -50, 0, 0.24, 0.24, 0.24, "#33401f")) end
  hidden(obj("boom", "ball", 0, -50, 0, 1, 1, 1, "#ff9a2a", { unlit = true }))
  if DESERT then -- ground goes here so map streaming never hides it
    add(obj("land", "desert_land", 250, 0, 250, 1, 1, 1))
    -- the terrain now covers the whole 500 m map; this ring only fills the horizon outside it
    add(obj("sandW", "box", -1000, -0.15, 250, 2000, 0.3, 5000, "#d1b070"))
    add(obj("sandE", "box", 1500, -0.15, 250, 2000, 0.3, 5000, "#d1b070"))
    add(obj("sandN", "box", 250, -0.15, -1000, 500, 0.3, 2000, "#d1b070"))
    add(obj("sandS", "box", 250, -0.15, 1500, 500, 0.3, 2000, "#d1b070"))
  end

  -- view models
  for _, p in ipairs({ { "att_dot", "box", "#ff3030" }, { "att_tube", "tube", "#1c1c20" }, { "att_mount", "box", "#1c1c20" },
                       { "att_muz", "tube", "#101012" }, { "att_grip", "box", "#2a2a2f" }, { "att_mag", "box", "#25252a" } }) do
    hidden(obj(p[1], p[2], 0, -50, 0, 1, 1, 1, p[3]))
  end
  for _, p in ipairs({ { "vm_rifle", "rifle" }, { "vm_m4", "m4" }, { "vm_ak", "ak74" }, { "vm_glock", "vm_glock" },
                       { "vm_sniper", "vm_sniper" }, { "vm_tube", "rpg" }, { "vm_hands", "hands" }, { "vm_stinger", "stinger" } }) do
    hidden(obj(p[1], p[2], 0, -50, 0, 1, 1, 1))
  end
  return t
end

-- ---------- destruction ----------
local MAXHP = { ["#"] = 2, W = 1, c = 1, b = 1, T = 1, u = 1, V = 1 }
local HP, ROOFHIT = {}, {}
local DEBP, SMKP = {}, {}
local rubNext, debNext, smkNext = 1, 1, 1
for i = 1, NDEB do DEBP[i] = { life = 0 } end
for i = 1, NSMK do SMKP[i] = { life = 0 } end

-- change a static object and queue the change for the next scene push
local function patch(o, p)
  local q = PEND[o.id] or {}
  for k, v in pairs(p) do o[k] = v; q[k] = v end
  PEND[o.id] = q
end

local function burst(x, y, z, color, count)
  for _ = 1, count do
    local d = DEBP[debNext]
    debNext = debNext % NDEB + 1
    d.x, d.y, d.z = x + random() - 0.5, y + random() * 1.5, z + random() - 0.5
    d.vx, d.vy, d.vz = random() * 8 - 4, 2 + random() * 5, random() * 8 - 4
    d.size, d.color, d.life, d.dirty = 0.18 + random() * 0.28, color, 1.0 + random() * 0.5, true
  end
end

local function smoke(x, y, z)
  local s = SMKP[smkNext]
  smkNext = smkNext % NSMK + 1
  s.x, s.y, s.z, s.life = x, y, z, 1.6
end

-- ---------- MBT shell scorch: smoke that fades + a black stain where the shell lands ----------
-- A global table on purpose: this script sits at Lua's limit of 200 locals.
-- px,py,pz = last free point of the shell, nx,ny,nz = first point inside something solid.
SCORCH = SCORCH or {}
SCORCH.N, SCORCH.next, SCORCH.sm = 24, 1, 1
function SCORCH.hit(px, py, pz, nx, ny, nz, vx, vz)
  local gy = groundY(nx, nz)
  local mode = nil                       -- floor, xwall or zwall; nil = no stain (tank, soldier or roof hit)
  if ny < gy then
    mode = "floor"
  elseif wallPoint(nx, ny, nz) then
    local hx, hz = wallPoint(nx, py, pz), wallPoint(px, py, nz)
    local hy = wallPoint(px, ny, pz)
    if hx and not hz then mode = "xwall"
    elseif hz and not hx then mode = "zwall"
    elseif hy and not hx and not hz then mode = nil
    elseif abs(vx) >= abs(vz) then mode = "xwall"
    else mode = "zwall" end
  end

  -- smoke puff: dark at the start, grey and see-through at the end, gone in about 4 s
  local sx, sy, sz = px, max(py, gy + 0.5), pz
  if mode == "floor" then sx, sy, sz = nx, gy + 0.5, nz end
  if SCORCH.ps == nil then SCORCH.ps = (kb.supports and kb.supports("particles3d")) and true or false end
  if SCORCH.ps then
    local k = SCORCH.sm
    SCORCH.sm = k % 5 + 1
    kb.scene("world", { particles = { ["ss" .. k] = {
      pos = { sx, sy, sz }, rate = 0, burst = 12, life = { 2.8, 4.6 }, speed = { 0.8, 2.2 }, dir = { 0, 1, 0 },
      spread = 35, drag = 0.7, jitter = 0.5, size = { 1.0, 2.8 }, spin = { -30, 30 },
      color = { 0.10, 0.10, 0.10, 0.75 }, colorEnd = { 0.32, 0.32, 0.32, 0 }, shape = "soft", max = 24 } } })
  else
    smoke(sx, sy, sz)
  end

  -- black stain
  local o = SCORCH.obj and SCORCH.obj[SCORCH.next]
  if not (mode and o) then return end
  SCORCH.next = SCORCH.next % SCORCH.N + 1
  local d = 2.2 + random() * 1.1
  local sc = { d, 0.02, d * (0.7 + random() * 0.3) }
  local pos, rot
  if mode == "floor" then
    pos, rot = { nx, gy + 0.09, nz }, { 0, random() * 180, 0 }
  elseif mode == "xwall" then
    local s = (vx > 0) and 1 or -1
    local plane = (s > 0) and floor(nx / CELL) * CELL or (floor(nx / CELL) + 1) * CELL
    pos, rot = { plane - s * 0.09, max(py, gy + d * 0.4), (pz + nz) / 2 }, { 0, 0, 90 }
  else
    local s = (vz > 0) and 1 or -1
    local plane = (s > 0) and floor(nz / CELL) * CELL or (floor(nz / CELL) + 1) * CELL
    pos, rot = { (px + nx) / 2, max(py, gy + d * 0.4), plane - s * 0.09 }, { 90, 0, 0 }
  end
  patch(o, { visible = true, pos = pos, rot = rot, scale = sc })
end

function TANK:hit(dmg, by)
  if (S.prep or 0) > 0 then return end
  if not self.alive or S.over then return end
  self.hp = self.hp - dmg
  sfx(150, 120, 0.3, "square", self.x, self.z)
  if self.driven then S.shake = max(S.shake, 0.45); S.hurt = min(1, S.hurt + 0.3) end
  if self.hp > 0 then return end
  if self.driven then self:eject() end
  self.alive, self.respawn, self.tgt = false, self.RESPAWN, nil
  PHYS.tankDown(self)
  dropAll(self)
  local tgy = groundY(self.x, self.z)
  burst(self.x, tgy + 1.5, self.z, "#3a4128", 14)
  for i = 1, 4 do smoke(self.x + random() * 4 - 2, tgy + 1.2 + i * 0.5, self.z + random() * 3 - 1.5) end
  S.boom = { x = self.x, y = tgy + 1.5, z = self.z, t = 0 }
  S.shake = max(S.shake, 0.5)
  sfx(60, 700, 0.5, "noise", self.x, self.z)
  TSND.boom(self.x, 1.5, self.z)
  if by and by.team and by.team ~= self.team then teamPoints(by.team, KILL_PTS) end
  feed((by and by.name or "?") .. "  >  " .. self.name, (by and by.team == "us") and "#8fc4ff" or "#ff8a7a")
end

function TANK:canDrive()
  if self.ai then return false end
  if not (PL.alive and self.alive) or S.over then return false end
  if self.driven then return true end
  local dx, dz = PL.x - self.x, PL.z - self.z
  return dx * dx + dz * dz < 64
end

-- the whole hull must sit on free ground
function TANK:free(x, z, yaw)
  local a = rad(yaw)
  local fx, fz, rx, rz = -sin(a), -cos(a), cos(a), -sin(a)
  for iu = -2, 2 do
    for iv = -1, 1 do
      local u, v = iu * self.HX / 2, iv * self.HZ
      if blocked(x + fx * u + rx * v, z + fz * u + rz * v, 0.05) then return false end
    end
  end
  return true
end

function TANK:hitTankAt(nx, nz, nyaw)
  local a = rad(nyaw)
  local afx, afz, arx, arz = -sin(a), -cos(a), cos(a), -sin(a)
  for _, tk in ipairs(TANKS) do
    if tk ~= self and tk.alive then
      local b = rad(tk.yaw)
      local bfx, bfz, brx, brz = -sin(b), -cos(b), cos(b), -sin(b)
      local dx, dz = tk.x - nx, tk.z - nz
      local function separated(ux, uz)
        local d = abs(dx * ux + dz * uz)
        local e = self.HX * abs(afx * ux + afz * uz) + self.HZ * abs(arx * ux + arz * uz)
               + tk.HX * abs(bfx * ux + bfz * uz) + tk.HZ * abs(brx * ux + brz * uz)
        return d > e + 0.05
      end
      if not (separated(afx, afz) or separated(arx, arz) or separated(bfx, bfz) or separated(brx, brz)) then
        return tk
      end
    end
  end
  return nil
end

function TANK:tryMove(nx, nz, nyaw)
  if self:hitTankAt(nx, nz, nyaw) then return false end
  if self:free(nx, nz, nyaw) then return true end
  if self.crushFn then self:crushFn(nx, nz, nyaw) end
  return self:free(nx, nz, nyaw)
end

function TANK:runOver()
  for _, e in ipairs(BOTS) do
    if e.alive and not e.mount then
      local u, v = self:loc(e.x, e.z)
      if abs(u) < self.HX and abs(v) < self.HZ then hurt(e, 999, self, false) end
    end
  end
  if not (TANK.driven or TANK4.driven) and PL.alive and not PL.mount and not PL.fly then
    local u, v = self:loc(PL.x, PL.z)
    if abs(u) < self.HX and abs(v) < self.HZ then hurt(PL, 999, self, false) end
  end
end

function TANK:eject()
  self.driven = false
  PL.hp = self.php or 100
  local a = rad(self.yaw)
  local fx, fz, rx, rz = -sin(a), -cos(a), cos(a), -sin(a)
  local spots = { { 0, 3.2 }, { 0, -3.2 }, { -5.2, 0 }, { 5.2, 0 } }
  for _, s in ipairs(spots) do
    local x, z = self.x + fx * s[1] + rx * s[2], self.z + fz * s[1] + rz * s[2]
    if not blocked(x, z) then PL.x, PL.z = x, z; PL.y = groundY(x, z); return end
  end
  PL.x, PL.z = self.x + rx * 3.2, self.z + rz * 3.2
  PL.y = groundY(PL.x, PL.z)
end

function TANK:toggle()
  if self.driven then self:eject(); tone(200, 100, 0.15, "square"); return end
  self.driven = true
  self.php = PL.hp
  PL.scoped = false
  PL.yaw = self.tur
  PL.pitch = 0
  PL.x, PL.z = self.x, self.z
  tone(140, 140, 0.2, "square")
end

function TANK:shoot()
  self.cd = self.FCD or 3
  local ya, pa = rad(PL.yaw), rad(PL.pitch)
  local cp = cos(pa)
  local dx, dy, dz = -sin(ya) * cp, sin(pa), -cos(ya) * cp
  local cd = self.camD or 9
  local cx, cy, cz = self.x + sin(ya) * cd, (self.y or 0) + 4.6, self.z + cos(ya) * cd
  local px, py, pz = cx + dx * 70, cy + dy * 70 + 2.1, cz + dz * 70
  local mx, my, mz = self.x - sin(ya) * (self.MZ or 5.6), self.MY or 2.0, self.z - cos(ya) * (self.MZ or 5.6)
  local ex, ey, ez = px - mx, py - my, pz - mz
  local len = sqrt(ex * ex + ey * ey + ez * ez)
  fireRocket(PL, mx, my, mz, ex / len, ey / len, ez / len)
  if self.ifv then RK[#RK].ifv = true else RK[#RK].tank = true end
  RK[#RK].skip = self   -- the IFV muzzle is inside its own hit box
  sfx(70, 400, 0.45, "noise", self.x, self.z)
  TSND.gun(mx, my, mz, self.kind)
  S.shake = max(S.shake, 0.25)
end

function TANK:drive(dt)
  PL.moving, PL.scoped, PL.firePress = false, false, false
  PL.hp = self.hp
  local mx, my = 0, 0
  if U.move then mx, my = U.sx or 0, U.sy or 0 end
  if abs(mx) > 0.15 then
    local ny = (self.yaw - mx * (self.TURN or 55) * dt) % 360
    if self:tryMove(self.x, self.z, ny) then self.yaw = ny end
  end
  if abs(my) > 0.15 then
    local k = clamp(-my * 1.2, -1, 1)
    local sp = k * (k > 0 and (self.TOPSP or 7) or (self.REVSP or 3.5))
    local a = rad(self.yaw)
    local dx, dz = -sin(a) * sp * dt, -cos(a) * sp * dt
    if self:tryMove(self.x + dx, self.z + dz, self.yaw) then self.x, self.z = self.x + dx, self.z + dz
    elseif self:tryMove(self.x + dx, self.z, self.yaw) then self.x = self.x + dx
    elseif self:tryMove(self.x, self.z + dz, self.yaw) then self.z = self.z + dz end
  end
  if abs(mx) > 0.15 or abs(my) > 0.15 then
    self:runOver()
    self.snd = (self.snd or 0) - dt
    if self.snd <= 0 then self.snd = 0.2; if not TSND.on() then tone(45 + random() * 15, 70, 0.1, "noise") end end
  end
  PL.x, PL.z = self.x, self.z
  self.tur = PL.yaw % 360
  local prevCd = self.cd or 0
  self.cd = max(0, prevCd - dt)
  if prevCd > 0 and self.cd == 0 and self.kind == "leopard2a8" then
    TSND.leopardReload(self.x, (self.y or 0) + (self.MY or 2.0), self.z)
  end
  if U.fire and self.cd <= 0 then self:shoot() end
  self.mgT = (self.mgT or 0) - dt
  if U.mg and self.mgT <= 0 then self.mgT = 0.1; self:mg() end
end

-- turret machine gun: hits the nearest visible enemy soldier along the aim line
function TANK:mg()
  local ya = rad(PL.yaw + (random() - 0.5) * 2)
  local dx, dz = -sin(ya), -cos(ya)
  local gy = (self.y or 0) + (self.MY or 2.0) + 0.7
  local best, bd = nil, 70
  for _, e in ipairs(BOTS) do
    if e.alive and e.team ~= self.team and not e.mount then
      local ex, ez = e.x - self.x, e.z - self.z
      local along, side = ex * dx + ez * dz, abs(ex * dz - ez * dx)
      if along > 3 and along < bd and side < 1.2 and los(self.x, gy, self.z, e.x, (e.y or 0) + 1.2, e.z) then best, bd = e, along end
    end
  end
  spark(self.x + dx * 3, gy, self.z + dz * 3, 0.3, "#ffe08a", 0.06)
  if best then
    PL.hitMark, PL.hitMarkKill = 0.12, false
    spark(best.x, (best.y or 0) + 1.2, best.z, 0.25, "#ff5a3a", 0.1)
    hurt(best, 14, PL, false)
  end
  sfx(160, 40, 0.2, "noise", self.x, self.z)
end

-- AI driver: pathfind toward the fight, crush whatever is in the way
function TANK:aiDrive(dt)
  if (self.rev or 0) > 0 then            -- stuck: back out while turning
    self.rev = self.rev - dt
    local ny = (self.yaw + self.revDir * (self.AITURN or 30) * dt) % 360
    if self:tryMove(self.x, self.z, ny) then self.yaw = ny end
    local a = rad(self.yaw)
    local mx, mz = sin(a) * 3 * dt, cos(a) * 3 * dt
    if self:tryMove(self.x + mx, self.z + mz, self.yaw) then self.x, self.z = self.x + mx, self.z + mz end
    return
  end
  self.pathT = (self.pathT or 0) - dt
  local wp = self.path and self.path[self.pi]
  if self.pathT <= 0 or not wp then
    self.pathT = 2.5 + random() * 2
    local gx, gz
    local tk = TANK.nearestEnemy(self.team, self.x, self.z)
    if tk then gx, gz = tk.x, tk.z end
    if not gx then
      local f = flagTarget(self.team, self.x, self.z)
      gx, gz = (f.cx - 0.5) * CELL + (random() * 2 - 1) * 10, (f.cz - 0.5) * CELL + (random() * 2 - 1) * 10
    end
    if GRID then
      local ok, path = pcall(function() return (VGRID or GRID):find(self.x, self.z, gx, gz, { smooth = true }) end)
      if not (ok and path and #path > 0) then
        ok, path = pcall(function() return GRID:find(self.x, self.z, gx, gz, { smooth = true }) end)
      end
      if ok and path and #path > 0 then self.path, self.pi = path, 1 end
    end
    if not (self.path and self.path[self.pi]) then self.path, self.pi = { { gx, gz } }, 1 end
  end
  wp = self.path and self.path[self.pi]
  if wp then
    local wx, wz = wp[1] or wp.x, wp[2] or wp.z
    local dx, dz = wx - self.x, wz - self.z
    local d = sqrt(dx * dx + dz * dz)
    if d < 3.5 then
      self.pi = self.pi + 1
    else
      local diff = angdiff(deg(atan(-dx, -dz)), self.yaw)
      local ny = (self.yaw + clamp(diff, -(self.AITURN or 30) * dt, (self.AITURN or 30) * dt)) % 360
      -- hold 35 m from a visible enemy tank, steer around any tank ahead
      local stop, t = false, self.tgt
      if t and t.isTank and t.alive and (t.x - self.x) ^ 2 + (t.z - self.z) ^ 2 < 1225 then stop = true end
      self.holding = stop
      for _, tk in ipairs(TANKS) do
        if tk ~= self and tk.alive then
          local ox, oz = tk.x - self.x, tk.z - self.z
          local od, off = ox * ox + oz * oz, angdiff(deg(atan(-ox, -oz)), self.yaw)
          if od < 196 and abs(off) < 50 then
            diff = off > 0 and -45 or 45
            ny = (self.yaw + clamp(diff, -(self.AITURN or 30) * dt, (self.AITURN or 30) * dt)) % 360
            if od < 90 then stop = true end
          end
        end
      end
      if self:tryMove(self.x, self.z, ny) then self.yaw = ny end
      if abs(diff) < 50 and not stop then
        local a = rad(self.yaw)
        local sp = d > 25 and (self.AISP or 6) or (self.AISP2 or 4)
        local mx, mz = -sin(a) * sp * dt, -cos(a) * sp * dt
        if self:tryMove(self.x + mx, self.z + mz, self.yaw) then self.x, self.z = self.x + mx, self.z + mz
        elseif self:tryMove(self.x + mx, self.z, self.yaw) then self.x = self.x + mx
        elseif self:tryMove(self.x, self.z + mz, self.yaw) then self.z = self.z + mz end
        self:runOver()
        self.snd = (self.snd or 0) - dt
        if self.snd <= 0 then self.snd = 0.35; if not TSND.on() then sfx(42 + random() * 10, 60, 0.12, "noise", self.x, self.z) end end
      end
    end
  end
  self.stk = (self.stk or 0) + dt
  if self.stk > 1.6 then
    local ddx, ddz = self.x - (self.px or self.x), self.z - (self.pz or self.z)
    if ddx * ddx + ddz * ddz < 0.3 then
      if not self.holding then self.rev, self.revDir = 1.4, (random() < 0.5) and -1 or 1 end
      self.path, self.pi, self.pathT = nil, 1, 0
    end
    self.px, self.pz, self.stk = self.x, self.z, 0
  end
end

function TANK:update(dt)
  if self.alive then self.y = groundY(self.x, self.z) end
  if not self.alive then
    self.respawn = self.respawn - dt
    if self.respawn <= 0 then self:reset() end
    return
  end
  if self.driven then return end
  if (S.prep or 0) > 0 then return end
  if self.ai then self:aiDrive(dt) end
  self.scan = self.scan - dt
  if self.scan <= 0 then
    self.scan = 0.3
    local best, bd = nil, 4900
    local function consider(e, ey)
      if e.alive and e.team ~= self.team and (e.prot or 0) <= 0 and not e.mount then
        local dx, dz = e.x - self.x, e.z - self.z
        local d2 = dx * dx + dz * dz
        if d2 < bd and los(self.x, (self.y or 0) + 2.4, self.z, e.x, ey, e.z) then best, bd = e, d2 end
      end
    end
    for _, e in ipairs(BOTS) do consider(e, (e.y or 0) + 1.2) end
    if not (TANK.driven or TANK4.driven or PL.fly) then consider(PL, (PL.y or 0) + 1.2) end
    for _, tk in ipairs(TANKS) do if tk ~= self then consider(tk, (tk.y or 0) + 2.2) end end
    self.tgt = best
  end
  local t = self.tgt
  if not (t and t.alive) then return end
  local dx, dz = t.x - self.x, t.z - self.z
  local diff = angdiff(deg(atan(-dx, -dz)), self.tur)
  self.tur = (self.tur + clamp(diff, -40 * dt, 40 * dt)) % 360
  local prevCd = self.cd or 0
  self.cd = self.cd - dt
  if prevCd > 0 and self.cd <= 0 and self.kind == "leopard2a8" then
    TSND.leopardReload(self.x, (self.y or 0) + (self.MY or 2.0), self.z)
  end
  if self.cd <= 0 and abs(diff) < 3 then
    local d = sqrt(dx * dx + dz * dz)
    local a = rad(self.tur)
    local mx, mz = self.x - sin(a) * (self.MZ or 5.6), self.z - cos(a) * (self.MZ or 5.6)
    local ex, ey, ez = t.x - mx, (t.y or 0) - (self.y or 0) - 0.95 + 0.5 * (d / 34) ^ 2, t.z - mz
    local len = sqrt(ex * ex + ey * ey + ez * ez)
    fireRocket(self, mx, (self.y or 0) + (self.MY or 1.95), mz, ex / len, ey / len, ez / len)
    if self.ifv then RK[#RK].ifv = true else RK[#RK].tank = true end
    TSND.gun(mx, (self.y or 0) + (self.MY or 1.95), mz, self.kind)
    self.cd = self.FCD or 7
  end
end

local function breakCell(x, z)
  local key = z * GW + x
  HP[key] = 0   -- so restoreMap brings back crushed props too
  MAPT[z][x] = "."
  SOLIDA[key] = false
  local col = "#8d8a84"
  for _, o in ipairs(CELLOBJ[key] or {}) do
    col = ORIG[o.id] or col
    patch(o, { visible = false })
    for _, c in ipairs(MAPW.cells[o.id] or {}) do
      if c[1] ~= x or c[2] ~= z then MAPT[c[2]][c[1]] = "."; SOLIDA[c[2] * GW + c[1]] = false end
    end
  end
  if GRID then pcall(function() GRID:block(cw(x), cw(z), false) end) end
  local r = RUB[rubNext]
  if r then
    rubNext = rubNext % NRUB + 1
    patch(r, { visible = true, pos = { cw(x), groundY(cw(x), cw(z)) + 0.1 + random() * 0.06, cw(z) },
               scale = { 1.5 + random() * 0.6, 0.22 + random() * 0.2, 1.5 + random() * 0.6 },
               rot = { 0, random() * 50 - 25, 0 }, material = { color = shade(col, 0.65) } })
  end
  local cgy = groundY(cw(x), cw(z))
  burst(cw(x), cgy + 1.4, cw(z), col, 4)
  smoke(cw(x), cgy + 1.0, cw(z))
  for i, rf in ipairs(ROOFS) do
    if x >= rf[1] and x <= rf[3] and z >= rf[2] and z <= rf[4] then
      ROOFHIT[i] = (ROOFHIT[i] or 0) + 1
      if ROOFHIT[i] == ((rf[3] - rf[1] == 6) and 14 or 8) and ROOFOBJ[i] then   -- furnished houses need more hits
        patch(ROOFOBJ[i], { visible = false })
        for _ = 1, 4 do
          local bx, bz = cw(random(rf[1], rf[3])), cw(random(rf[2], rf[4]))
          local rgy = groundY(bx, bz)
          burst(bx, rgy + 5.0, bz, shade(rf[5], 0.62), 4)
          smoke(bx, rgy + 3.0, bz)
        end
        banner("BUILDING COLLAPSED", "#ffd84a", 2.5)
        local rcx, rcz = (rf[1] + rf[3] - 1) * CELL / 2, (rf[2] + rf[4] - 1) * CELL / 2
        for _ = 1, 5 do   -- roof slabs drop into the rooms as real Jolt bodies
          TOWER.chunk(rcx + random() * 8 - 4, 6.0 + random() * 1.5, rcz + random() * 8 - 4,
            2.5 + random() * 2.5, 0.4, 2.5 + random() * 2.5, "#5a4a40", random() * 2 - 1, random() * 2, random() * 2 - 1)
        end
        sfx(50, 900, 0.5, "noise", cw(x), cw(z))
      end
    end
  end
end

-- MBT plough: flatten every destructible cell under the hull (BF6 style).
-- Rocks and the map border have no MAXHP entry, so they still stop the tank.
TANK.crushFn = function(self, x, z, yaw)
  local a = rad(yaw)
  local fx, fz, rx, rz = -sin(a), -cos(a), cos(a), -sin(a)
  local crushed = 0
  for iu = -2, 2 do
    for iv = -1, 1 do
      local u, v = iu * self.HX / 2, iv * self.HZ
      local px, pz = x + fx * u + rx * v, z + fz * u + rz * v
      local cx, cz = floor(px / CELL) + 1, floor(pz / CELL) + 1
      if cx >= 2 and cz >= 2 and cx <= GW - 1 and cz <= GH - 1 and MAXHP[MAPT[cz][cx]] then
        breakCell(cx, cz)
        crushed = crushed + 1
        if crushed >= 6 then
          sfx(85, 150, 0.3, "noise", self.x, self.z)
          S.shake = max(S.shake, 0.2)
          return crushed
        end
      end
    end
  end
  if crushed > 0 then
    sfx(85, 150, 0.3, "noise", self.x, self.z)
    S.shake = max(S.shake, 0.2)
  end
  return crushed
end

-- ---------- falling skyscrapers ----------
TOWER = { falling = {}, mp = {}, jc = {}, mn = 0, jn = 0, pb = {} }
-- wreckage pools: big heap balls (static Jolt colliders) and loose chunks (dynamic Jolt bodies)
function TOWER.build(hidden, obj)
  TOWER.mp, TOWER.jc, TOWER.mn, TOWER.jn = {}, {}, 0, 0
  for i = 1, 28 do
    TOWER.mp[i] = hidden(obj("tmp" .. i, "ball", 0, -60, 0, 1, 1, 1, "#5d5852", { specular = 0.03, shininess = 4 }))
  end
  for i = 1, 40 do
    TOWER.jc[i] = hidden(obj("tjc" .. i, "box", 0, -60, 0, 1, 1, 1, "#6a655e", { specular = 0.03, shininess = 4 }))
  end
end
function TOWER.col()
  local c = { "#5d5852", "#6e675e", "#4a4641", "#7a7268", "#58534d", "#85796b" }
  return c[random(1, #c)]
end
-- one piece of wreckage: a Jolt box when physics is on, otherwise it just lies where it lands
function TOWER.chunk(x, y, z, sx, sy, sz, col, vx, vy, vz)
  if #TOWER.jc == 0 then return end
  local k = TOWER.jn % #TOWER.jc + 1
  TOWER.jn = k
  local o = TOWER.jc[k]
  if o.pb and PHYS.world then pcall(kb.physics.remove, PHYS.world, o.pb) end
  o.pb = nil
  local rot = { random() * 360, random() * 360, random() * 360 }
  patch(o, { visible = true, pos = { x, y, z }, scale = { sx, sy, sz }, rot = rot,
             material = { color = col, specular = 0.03, shininess = 4 } })
  if PHYS.on and PHYS.world then
    local ok, id = pcall(kb.physics.addBody, PHYS.world, { shape = "box", size = { sx / 2, sy / 2, sz / 2 },
      pos = { x, y, z }, rot = rot, mass = max(10, sx * sy * sz * 2), friction = 0.8, restitution = 0.15,
      angularDamping = 0.25, bind = { layer = "world", object = o.id } })
    if ok and id then
      o.pb = id
      pcall(kb.physics.setVelocity, PHYS.world, id, { vx or 0, vy or 0, vz or 0 })
      return
    end
  end
  patch(o, { pos = { x, groundY(x, z) + sy * 0.4, z }, rot = { random() * 20 - 10, random() * 360, random() * 20 - 10 } })
end
-- the pile a fallen skyscraper leaves: a line of huge heaps along the fall, plus a rain of Jolt chunks
function TOWER.pile(x, z, fx, fz, h)
  local nm = clamp(floor(h / 5), 7, 14)
  local len = h * 0.92
  for i = 1, nm do
    if #TOWER.mp == 0 then break end
    local d = 6 + (i - 1) * (len - 6) / (nm - 1)
    local side = random() * 14 - 7
    local px, pz = x + fx * d - fz * side, z + fz * d + fx * side
    local hh = (3 + random() * 3.5) * (1.25 - 0.6 * d / h)
    local w = 11 + random() * 7
    local k = TOWER.mn % #TOWER.mp + 1
    TOWER.mn = k
    local o = TOWER.mp[k]
    if o.pb and PHYS.world then pcall(kb.physics.remove, PHYS.world, o.pb) end
    o.pb = nil
    local gy = groundY(px, pz)
    patch(o, { visible = true, pos = { px, gy + hh * 0.25, pz }, scale = { w, hh, w * (0.7 + random() * 0.4) },
               rot = { 0, random() * 180, 0 }, material = { color = TOWER.col(), specular = 0.03, shininess = 4 } })
    if PHYS.on and PHYS.world then
      local ok, bid = pcall(kb.physics.addBoxes, PHYS.world,
        { { pos = { px, gy + hh * 0.25, pz }, size = { w * 0.28, hh * 0.35, w * 0.28 } } }, { friction = 0.9, restitution = 0.1 })
      if ok and bid then o.pb = bid end
    end
  end
  for _ = 1, 14 do
    local d = 8 + random() * (len - 8)
    local side = random() * 16 - 8
    TOWER.chunk(x + fx * d - fz * side, groundY(x, z) + 5 + random() * 14, z + fz * d + fx * side,
      1.6 + random() * 2.6, 1.0 + random() * 2.2, 1.6 + random() * 2.6, TOWER.col(),
      fx * random() * 6, 2 + random() * 4, fz * random() * 6)
  end
end
function TOWER.hit(g)
  local pow = g.arty and 3 or ((g.ifv or g.heli) and 0.25 or 2)
  for _, o in ipairs(MAPW.objs) do
    if not o.falling and o.id:match("^sky") then
      local dx, dz = g.x - o.pos[1], g.z - o.pos[3]
      if max(abs(dx), abs(dz)) < (g.arty and 20 or 16.5) then
        o.dmg = (o.dmg or 0) + pow
        if o.dmg >= 12 then   -- falls away from the last hit
          local fx, fz = 0, 0
          if abs(dx) > abs(dz) then fx = dx > 0 and -1 or 1 else fz = dz > 0 and -1 or 1 end
          o.falling, o.pos0, o.rot0 = true, { o.pos[1], o.pos[2], o.pos[3] }, o.rot
          TOWER.falling[#TOWER.falling + 1] = { o = o, t = 0, dust = 0, n = 0, shed = 0.8, fx = fx, fz = fz, by = g.owner }
          banner("SKYSCRAPER COMING DOWN", "#ff5a3a", 3)
          sfx(32, 1600, 0.8, "noise", o.pos[1], o.pos[3])
        end
      end
    end
  end
end
function TOWER.update(dt)
  for i = #TOWER.falling, 1, -1 do
    local f = TOWER.falling[i]
    local o = f.o
    local x, y, z, h = o.pos0[1], o.pos0[2], o.pos0[3], o.scale[2]
    f.t = f.t + dt
    local k = min(1, f.t / 4.5) ^ 2
    patch(o, { pos = { x, y - h * 0.4 * k, z }, rot = { f.fz * 80 * k, 0, -f.fx * 80 * k } })
    S.shake = max(S.shake, 0.6 * k)
    if f.t >= f.shed and f.t < 4.3 then   -- pieces tear off the tilting tower and fall as Jolt bodies
      f.shed = f.t + 0.28
      local s = 0.35 + random() * 0.65
      local a = rad(80 * k)
      local d = s * h * sin(a)
      TOWER.chunk(x + f.fx * d + random() * 6 - 3, max(2, s * h * cos(a) - h * 0.4 * k), z + f.fz * d + random() * 6 - 3,
        1.5 + random() * 2.5, 1.0 + random() * 2, 1.5 + random() * 2.5, TOWER.col(),
        f.fx * (2 + random() * 5), -1, f.fz * (2 + random() * 5))
    end
    if f.t >= f.dust then
      f.dust, f.n = f.t + 0.7, f.n + 1
      ARTY.fx(x + f.fx * 9, groundY(x, z), z + f.fz * 9, f.n)
    end
    if f.t >= 4.5 then
      patch(o, { visible = false })
      for _, c in ipairs(MAPW.cells[o.id] or {}) do
        local key = c[2] * GW + c[1]
        MAPT[c[2]][c[1]] = "."; SOLIDA[key] = false; HP[key] = 0
        if GRID then pcall(function() GRID:block(cw(c[1]), cw(c[2]), false) end) end
      end
      if TOWER.pb and TOWER.pb[o.id] and PHYS.world then pcall(kb.physics.remove, PHYS.world, TOWER.pb[o.id]) end   -- its invisible 6.5 m block goes away
      TOWER.pile(x, z, f.fx, f.fz, h)
      for n = 1, 6 do
        local d = 10 + n * h * 0.13
        local px, pz = x + f.fx * d, z + f.fz * d
        burst(px, groundY(px, pz) + 2, pz, "#77726b", 8)
        ARTY.fx(px, groundY(px, pz), pz, n)
      end
      local function under(e)
        local ax, az = e.x - x, e.z - z
        local along = ax * f.fx + az * f.fz
        return along > 0 and along < h * 0.75 and abs(ax * f.fz - az * f.fx) < 11
      end
      for _, b in ipairs(BOTS) do if b.alive and not b.mount and under(b) then hurt(b, 500, f.by, false) end end
      if PL.alive and not PL.fly and under(PL) then hurt(PL, 500, f.by, false) end
      for _, tk in ipairs(TANKS) do if tk.alive and under(tk) then tk:hit(60, f.by) end end
      S.shake = 1.7
      sfx(28, 1800, 1, "noise", x, z)
      TSND.boom(x, 2, z)
      table.remove(TOWER.falling, i)
    end
  end
end
function TOWER.reset()
  for _, o in ipairs(MAPW.objs) do
    if o.rot0 then patch(o, { visible = true, pos = o.pos0, rot = o.rot0 }) end
    o.dmg, o.falling, o.pos0, o.rot0 = nil, nil, nil, nil
  end
  for _, o in ipairs(TOWER.mp) do patch(o, { visible = false }); o.pb = nil end
  for _, o in ipairs(TOWER.jc) do patch(o, { visible = false }); o.pb = nil end
  TOWER.mn, TOWER.jn = 0, 0
  TOWER.falling = {}
end

blastMap = function(x, z, rocket, big)
  local reach = big or (rocket and 2.4 or 1.8)
  for cz = max(2, floor((z - reach) / CELL) + 1), min(GH - 1, floor((z + reach) / CELL) + 1) do
    for cx = max(2, floor((x - reach) / CELL) + 1), min(GW - 1, floor((x + reach) / CELL) + 1) do
      local most = MAXHP[MAPT[cz][cx]]
      if most then
        local dx, dz = max(abs(x - cw(cx)) - CELL / 2, 0), max(abs(z - cw(cz)) - CELL / 2, 0)
        local d = sqrt(dx * dx + dz * dz)
        local dmg = 0
        if d <= reach then dmg = (rocket and (big or d <= 1.2)) and 2 or 1 end
        if dmg > 0 then
          local key = cz * GW + cx
          HP[key] = (HP[key] or most) - dmg
          if HP[key] <= 0 then
            breakCell(cx, cz)
          else
            -- damage tint: mild, scales with HP. Models without their own colour (houses, cars...)
            -- multiply from white, so they darken a little instead of going black.
            local frac = clamp(HP[key] / most, 0, 1)
            for _, o in ipairs(CELLOBJ[key] or {}) do
              local base = ORIG[o.id]
              local tint
              if base then tint = shade(base, 0.62 + 0.38 * frac) else tint = shade("#ffffff", 0.72 + 0.28 * frac) end
              patch(o, { material = { color = tint, specular = 0.04, shininess = 6 } })
            end
            local first = (CELLOBJ[key] or {})[1]
            if first then burst(cw(cx), groundY(cw(cx), cw(cz)) + 1.4, cw(cz), ORIG[first.id] or "#8d8a84", 2) end
          end
        end
      end
    end
  end
end

local function restoreMap()
  TOWER.reset()
  for z = 1, GH do
    for x = 1, GW do MAPT[z][x] = MAPT0[z][x] end
  end
  for key in pairs(HP) do
    for _, o in ipairs(CELLOBJ[key] or {}) do
      patch(o, { visible = true, material = { color = ORIG[o.id] or "#ffffff", specular = 0.04, shininess = 6 } })
    end
  end
  for _, o in ipairs(ROOFOBJ) do patch(o, { visible = true }) end
  for _, o in ipairs(RUB) do patch(o, { visible = false }) end
  for _, d in ipairs(DEBP) do d.life = 0 end
  for _, s in ipairs(SMKP) do s.life = 0 end
  for _, o in ipairs(SCORCH and SCORCH.obj or {}) do patch(o, { visible = false }) end
  if SCORCH then SCORCH.next = 1 end
  HP, ROOFHIT = {}, {}
  rubNext = 1
end

local function updateDebris(dt)
  for _, d in ipairs(DEBP) do
    if d.life > 0 then
      d.life = d.life - dt
      d.vy = d.vy - 14 * dt
      d.x, d.y, d.z = d.x + d.vx * dt, d.y + d.vy * dt, d.z + d.vz * dt
      local dgy = groundY(d.x, d.z)
      if d.y < dgy + 0.12 then d.y, d.vx, d.vy, d.vz = dgy + 0.12, 0, 0, 0 end
    end
  end
  for _, s in ipairs(SMKP) do
    if s.life > 0 then s.life = s.life - dt; s.y = s.y + 1.2 * dt end
  end
end

-- ---------- Jolt physics (kb.physics) ----------
-- The script stays the boss of movement and rendering. Jolt adds real physics
-- on top: the four hulls are kinematic bodies and every soldier killed by a
-- tank becomes a dynamic ragdoll that tumbles, bounces off walls and gets
-- shoved aside by a passing tank. Off on builds without the plugin and in the
-- Studio preview; the hand-rolled ragdoll code stays as the fallback.
PHYS = { on = false, world = nil }
function PHYS.reset()
  PHYS.on = (kb.supports and kb.supports("physics")) and true or false
  if PHYS.world then pcall(kb.physics.destroy, PHYS.world); PHYS.world = nil end
  if not PHYS.on then return end
  local w = kb.physics.create({ gravity = { 0, -18, 0 } })
  if not w then PHYS.on = false; return end
  PHYS.world = w
  if TERR.on and kb.supports("terrainCollision") then
    local okT, mesh = pcall(kb.terrainMesh, TERR.file, TERR.place)
    if okT and mesh then pcall(kb.physics.addMesh, w, mesh) end
  end
  local wx, wz = GW * CELL, GH * CELL
  local boxes = { { pos = { wx / 2, -0.5, wz / 2 }, size = { wx / 2 + 20, 0.5, wz / 2 + 20 } } }
  local function box(x, z, hy, hx, hz, y)
    boxes[#boxes + 1] = { pos = { x, y or hy, z }, size = { hx, hy, hz } }
  end
  box(wx / 2, CELL / 2, 4, wx / 2, CELL / 2)
  box(wx / 2, wz - CELL / 2, 4, wx / 2, CELL / 2)
  box(CELL / 2, wz / 2, 4, CELL / 2, wz / 2)
  box(wx - CELL / 2, wz / 2, 4, CELL / 2, wz / 2)
  TOWER.pb = {}
  for _, r in ipairs(ROCKS) do
    local rw, rd = (r[3] - r[1] + 1) * CELL, (r[4] - r[2] + 1) * CELL
    local rcx, rcz = (r[1] - 1) * CELL + rw / 2, (r[2] - 1) * CELL + rd / 2
    if r.sky then   -- own body, so the block can be removed when the skyscraper falls
      local okS, bid = pcall(kb.physics.addBoxes, w, { { pos = { rcx, 3.25, rcz }, size = { rw / 2, 3.25, rd / 2 } } },
        { friction = 0.7, restitution = 0.2 })
      if okS and bid then TOWER.pb[r.sky] = bid end
    else
      box(rcx, rcz, 3.25, rw / 2, rd / 2)
    end
  end
  for z = 2, GH - 1 do
    for x = 2, GW - 1 do
      local c, px, pz = MAPT[z][x], cw(x), cw(z)
      if c == "#" then box(px, pz, 3.25, CELL / 2, CELL / 2)
      elseif c == "?" then   -- buildings are whole boxes in ROCKS
        local n1, n2 = MAPT[z - 1] and MAPT[z - 1][x] or "#", MAPT[z + 1] and MAPT[z + 1][x] or "#"
        local n3, n4 = MAPT[z][x - 1] or "#", MAPT[z][x + 1] or "#"
        if not (SOLIDC[n1] and SOLIDC[n2] and SOLIDC[n3] and SOLIDC[n4]) then
          box(px, pz, (c == "H") and 6.0 or 4.5, CELL / 2, CELL / 2, (c == "H") and 6.0 or 4.5)
        end
      elseif c == "W" then box(px, pz, 0.5, CELL / 2, CELL / 2); box(px, pz, 1.8, CELL / 2, CELL / 2, 4.2)
      elseif c == "c" then box(px, pz, 0.6, 0.85, 0.85)
      elseif c == "b" then box(px, pz, 0.5, 1.0, 0.8) end
    end
  end
  for z = 2, GH - 1 do
    for x = 2, GW - 1 do
      if MAPT[z][x] == "T" then box(cw(x), cw(z), 1.2, 0.225, 0.225) end
    end
  end
  for i = 1, #boxes, 2000 do   -- addBoxes takes up to 2048 at a time
    local part = {}
    for k = i, math.min(i + 1999, #boxes) do part[#part + 1] = boxes[k] end
    kb.physics.addBoxes(w, part, { friction = 0.7, restitution = 0.2 })
  end
  for _, tk in ipairs(TANKS) do tk.pbody = nil; if tk.alive then PHYS.tankUp(tk) end end
end
function PHYS.tankUp(tk)
  if not (PHYS.on and PHYS.world) or tk.pbody then return end
  tk.pbody = kb.physics.addBody(PHYS.world, { shape = "box", size = { tk.HX / 2, 1.0, tk.HZ / 2 },
    motion = "kinematic", pos = { tk.x, 1.0, tk.z }, rot = { 0, tk.yaw, 0 }, friction = 0.4 })
end
function PHYS.tankDown(tk)
  if PHYS.world and tk.pbody then pcall(kb.physics.remove, PHYS.world, tk.pbody) end
  tk.pbody = nil
end
function PHYS.ragdoll(e)
  if not (PHYS.on and PHYS.world) or e.pbody then return end
  local id = kb.physics.addBody(PHYS.world, { shape = "box", size = { 0.2, 0.5, 0.15 },
    pos = { e.x, 0.7, e.z }, rot = { 0, e.yaw or 0, 0 }, mass = 2, friction = 0.6, restitution = 0.3,
    bind = { layer = "world", object = "bt" .. e.id .. "body", offset = { 0, -0.5, 0 } } })
  if id then
    e.pbody = id
    kb.physics.setVelocity(PHYS.world, id, { e.rvx or 0, e.rvy or 2, e.rvz or 0 })
  end
end
function PHYS.drop(e)
  if PHYS.world and e.pbody then pcall(kb.physics.remove, PHYS.world, e.pbody) end
  e.pbody = nil
end
function PHYS.frame(dt)
  if not (PHYS.on and PHYS.world) then return end
  local ok, err = pcall(function()
    for _, tk in ipairs(TANKS) do
      if tk.alive and tk.pbody then
        kb.physics.kinematic(PHYS.world, tk.pbody, { tk.x, 1.0, tk.z }, { 0, tk.yaw, 0 }, dt)
      end
    end
    kb.physics.step(PHYS.world, dt)
  end)
  if not ok then PHYS.on = false; kb.log("block_front: physics off (" .. tostring(err) .. ")") end
end
function PHYS.shutdown()
  if PHYS.world then pcall(kb.physics.destroy, PHYS.world); PHYS.world = nil end
  for _, tk in ipairs(TANKS) do tk.pbody = nil end
  for _, b in ipairs(BOTS) do b.pbody = nil end
end

-- ---------- options and map streaming ----------
-- Options come from plugin.json "config" (kb.config). Streaming hides far scenery:
-- the map is cut into 20 m chunks, chunks past STREAM_R are not drawn, and they come
-- back as you walk closer. Game logic never looks at the scene, so bots, bullets and
-- rockets behave the same with streaming on or off.
local VW = { streamR = 120, resScale = RENDER_SCALE, resLock = false, set = false }   -- view options in one table (Lua allows only 200 locals in the main chunk)

local function readConfig()
  if VW.set then return end          -- the player used the on-screen switches: keep those until the plugin restarts
  local ok, c = pcall(kb.config)
  if not ok or type(c) ~= "table" then c = {} end
  local r = tostring(c.res or "auto")
  VW.resScale, VW.resLock = RENDER_SCALE, false
  if r == "1" or r == "1.0" then VW.resScale, VW.resLock = 1, true
  elseif r == "0.75" then VW.resScale, VW.resLock = 0.75, true end
  local s = tonumber(c.stream)
  VW.streamR = (s ~= nil) and s or 120
end

local CHS = 20                       -- chunk size in metres
local NCH = math.ceil(GW * CELL / CHS)
local CHUNKOBJ, CK, BYID, SVIS, CHUNK_ON = {}, {}, {}, {}, {}
local STREAMQ, qh, qt, streamT, streamBuilt = {}, 0, 0, 0, false
local STREAM_PAT = { "^w%d+$", "^ws%d+$", "^wl%d+$", "^cr%d+$", "^bar%d+$", "^tr%d+$", "^tc%d+$", "^tt%d+$",
                     "^bu%d+$", "^gp%d+$", "^gt%d+$", "^roof%d+$", "^rock%d+$", "^vf%d+$", "^hw%d", "^jw%d", "^wb%d+$", "^ap%d", "^dt%d+$" }

local function isScenery(id)
  for _, p in ipairs(STREAM_PAT) do
    if id:find(p) then return true end
  end
  return false
end

local function initStream()
  if streamBuilt then return end
  streamBuilt = true
  for _, o in ipairs(STATIC) do
    -- long blocks (map edge ridge, ground, roads) are always drawn
    if isScenery(o.id) and max(o.scale[1], o.scale[3]) <= 24 then
      local cx = clamp(floor(o.pos[1] / CHS), 0, NCH - 1)
      local cz = clamp(floor(o.pos[3] / CHS), 0, NCH - 1)
      local key = cz * NCH + cx
      CK[o.id], BYID[o.id] = key, o
      CHUNKOBJ[key] = CHUNKOBJ[key] or {}
      table.insert(CHUNKOBJ[key], o)
    end
  end
end

-- a chunk turns on inside STREAM_R and off again 12 m later, so it never flickers at the edge
local function chunkWanted(key, on)
  local cx, cz = key % NCH, floor(key / NCH)
  local dx, dz = (cx + 0.5) * CHS - PL.x, (cz + 0.5) * CHS - PL.z
  local d = sqrt(dx * dx + dz * dz)
  if on then return d < VW.streamR + 12 end
  return d < VW.streamR
end

-- first state, before the scene is built: no patches, the scene starts correct
local function streamPrime()
  initStream()
  STREAMQ, qh, qt, streamT = {}, 0, 0, 0
  local hidden = 0
  for key, list in pairs(CHUNKOBJ) do
    local on = (VW.streamR <= 0) or chunkWanted(key, false)
    CHUNK_ON[key] = on
    if not on then hidden = hidden + #list end
    for _, o in ipairs(list) do SVIS[o.id] = on and (o.visible ~= false) or false end
  end
  kb.log(string.format("block_front: resolution %d%%%s, streaming %s, %d objects hidden at start",
    floor(VW.resScale * 100 + 0.5), VW.resLock and " locked" or " auto", VW.streamR > 0 and (VW.streamR .. " m") or "off", hidden))
end

local function streamStep(dt)
  if VW.streamR <= 0 then return end
  streamT = streamT + dt
  if streamT >= 0.25 then
    streamT = 0
    for key, list in pairs(CHUNKOBJ) do
      local was = CHUNK_ON[key] or false
      local want = chunkWanted(key, was)
      if want ~= was then
        CHUNK_ON[key] = want
        for _, o in ipairs(list) do qt = qt + 1; STREAMQ[qt] = o end
      end
    end
  end
  -- send a few objects per frame so a chunk change never hitches (a big jump, like a respawn, goes at once)
  local n = (qt - qh > 300) and (qt - qh) or 40
  while n > 0 and qh < qt do
    qh = qh + 1
    local o = STREAMQ[qh]
    STREAMQ[qh] = nil
    local want = (CHUNK_ON[CK[o.id]] and o.visible ~= false) and true or false
    if SVIS[o.id] ~= want then
      local q = PEND[o.id] or {}
      q.visible = want
      PEND[o.id] = q
      SVIS[o.id] = want
    end
    n = n - 1
  end
  if qh >= qt then qh, qt = 0, 0 end
  -- a broken wall, a collapsed roof or a map restore must not show an object in a far chunk
  for oid, p in pairs(PEND) do
    if p.visible ~= nil and CK[oid] then
      local want = (CHUNK_ON[CK[oid]] and p.visible ~= false) and true or false
      p.visible = want
      SVIS[oid] = want
    end
  end
end

-- on-screen switches: resolution (auto -> 100% locked -> 75% locked) and map streaming (120 m -> 80 m -> off).
-- VW.apply is set to startRender further down; it rebuilds the 3D layer with the new values.
function VW.cycleRes()
  VW.set = true
  if not VW.resLock then VW.resScale, VW.resLock = 1, true
  elseif VW.resScale >= 0.9 then VW.resScale, VW.resLock = 0.75, true
  else VW.resScale, VW.resLock = RENDER_SCALE, false end
  kb.toast(VW.resLock and ("Resolution " .. floor(VW.resScale * 100 + 0.5) .. "% locked") or "Resolution auto")
  if VW.apply then VW.apply() end
end

function VW.cycleStream()
  VW.set = true
  if VW.streamR >= 120 then VW.streamR = 80 elseif VW.streamR > 0 then VW.streamR = 0 else VW.streamR = 120 end
  kb.toast(VW.streamR > 0 and ("Streaming " .. VW.streamR .. " m") or "Streaming off (whole map drawn)")
  if VW.apply then VW.apply() end
end

function VW.resText() return VW.resLock and tostring(floor(VW.resScale * 100 + 0.5)) or "AUTO" end
function VW.streamText() return VW.streamR > 0 and tostring(VW.streamR) or "OFF" end

local function ambientColor()
  if S.nv then return "#7fae86" end
  return "#5d6a80"
end

local function buildScene()
  local objs = {}
  for _, o in ipairs(STATIC) do
    if SVIS[o.id] == false and o.visible ~= false then
      -- streaming: far scenery starts hidden (a copy, so the real object keeps its own state)
      local c = {}
      for k, v in pairs(o) do c[k] = v end
      c.visible = false
      objs[#objs + 1] = c
    else
      objs[#objs + 1] = o
    end
  end
  local scene = {
    models = MODELS,
    camera = { pos = { PL.x, (PL.y or 0) + EYE_H, PL.z }, yaw = PL.yaw, pitch = PL.pitch, fov = BASE_FOV, near = 0.04, far = 260 },
    ambient = ambientColor(),
    fog = DESERT and { color = "#f4f4f2", density = 0.0065 } or { color = "#46414a", density = 0.009 },
    lights = { { type = "sun", dir = { -0.7, -0.45, -0.35 }, color = "#ff9a5a", intensity = 1.0 } },
    gi = { sky = "#6d6a7c", ground = "#33271e" },
    particles = {
      s1 = { pos = { 155, 1, 251 }, rate = 5, life = { 3, 5 }, speed = { 1.5, 2.5 }, dir = { 0, 1, 0 }, spread = 15, size = { 1.5, 6 }, color = { 0.12, 0.11, 0.11, 0.6 }, colorEnd = { 0.2, 0.2, 0.2, 0 }, max = 28 },
      s2 = { pos = { 251, 1, 155 }, rate = 5, life = { 3, 5 }, speed = { 1.5, 2.5 }, dir = { 0, 1, 0 }, spread = 15, size = { 1.5, 6 }, color = { 0.12, 0.11, 0.11, 0.6 }, colorEnd = { 0.2, 0.2, 0.2, 0 }, max = 28 },
      s3 = { pos = { 251, 1, 347 }, rate = 5, life = { 3, 5 }, speed = { 1.5, 2.5 }, dir = { 0, 1, 0 }, spread = 15, size = { 1.5, 6 }, color = { 0.12, 0.11, 0.11, 0.6 }, colorEnd = { 0.2, 0.2, 0.2, 0 }, max = 28 },
      s4 = { pos = { 347, 1, 251 }, rate = 5, life = { 3, 5 }, speed = { 1.5, 2.5 }, dir = { 0, 1, 0 }, spread = 15, size = { 1.5, 6 }, color = { 0.12, 0.11, 0.11, 0.6 }, colorEnd = { 0.2, 0.2, 0.2, 0 }, max = 28 },
    },
    shadows = false, ao = false, culling = true, drawDistance = 170,
    objects = objs,
  }
  if VW.resLock then scene.autoQuality = false end   -- locked resolution: the engine must not lower it
  return scene
end

-- ---------- post effect ----------
local FX = [==[
precision mediump float;
varying vec2 vUv;
uniform float uT;
uniform vec3 iResolution;
uniform float uHurt;
uniform float uScope;
uniform float uNV;
uniform float uFlash;
uniform float uDark;
float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
void main() {
  vec2 uv = vUv;
  vec2 p = uv - 0.5;
  p.x *= iResolution.x / iResolution.y;
  float r = length(p);
  float vig = smoothstep(0.30, 0.95, r);
  vec3 rgb = vec3(0.0);
  float a = 0.0;
  // night vision: green wash, grain, scanlines
  if (uNV > 0.5) {
    float g = hash(floor(uv * iResolution.xy * 0.5) + floor(uT * 24.0));
    float scan = 0.5 + 0.5 * sin(uv.y * iResolution.y * 1.5);
    float la = 0.20 + 0.18 * g + 0.06 * scan + 0.35 * vig;
    rgb = vec3(0.05, 0.9, 0.2) * la;
    a = la;
  }
  // hurt: red edges
  float ha = uHurt * (0.12 + 0.65 * vig);
  rgb = rgb * (1.0 - ha) + vec3(0.8, 0.02, 0.02) * ha;
  a = a * (1.0 - ha) + ha;
  // scope: black outside the lens, thin cross
  if (uScope > 0.5) {
    float outside = smoothstep(0.42, 0.44, r);
    float cross = 0.0;
    if (r < 0.43 && (abs(p.x) < 0.0012 || abs(p.y) < 0.0012) && r > 0.01) cross = 0.85;
    float la = max(outside, cross);
    rgb = rgb * (1.0 - la);
    a = a * (1.0 - la) + la;
  }
  // dark (dead)
  rgb = rgb * (1.0 - uDark * 0.6);
  a = a * (1.0 - uDark * 0.6) + uDark * 0.6;
  // flash (grenade)
  rgb = rgb * (1.0 - uFlash) + vec3(1.0) * uFlash;
  a = a * (1.0 - uFlash) + uFlash;
  a = clamp(a, 0.0, 1.0);
  rgb = min(rgb, vec3(a));
  gl_FragColor = vec4(rgb, a);
}
]==]

local function fxUniforms()
  local scoped = PL.scoped and PL.alive and weapon().id == "sniper"
  return {
    uHurt = clamp(S.hurt, 0, 1),
    uScope = scoped and 1.0 or 0.0,
    uNV = S.nv and 1.0 or 0.0,
    uFlash = clamp(S.flash, 0, 1),
    uDark = PL.alive and 0.0 or 0.6,
  }
end

-- ---------- scene push ----------
-- kb.scene is a patch: only what we send changes engine-side. One persistent
-- descriptor per object id (with reused pos/rot/scale tables) is sent only
-- when a field really changed, so a push allocates almost nothing and the
-- engine rebuilds only the objects that moved (fewer, smaller GC spikes).
-- global on purpose: BANANA.push (line ~2015) uses SC, and a local declared here is invisible to code above it
SC = { cache = {}, send = {}, cam = {}, uni = {},
             kn = { "tank", "tank2", "tank3", "tank4", "tank5", "tank6", "tank7" },
             vm = { "vm_rifle", "vm_m4", "vm_ak", "vm_glock", "vm_sniper", "vm_tube", "vm_hands", "vm_stinger",
                    "att_dot", "att_tube", "att_mount", "att_muz", "att_grip", "att_mag" } }
function SC.same(a, b) return abs(a - b) < 1e-4 end
function SC.desc(id)
  local c = SC.cache[id]
  if not c then
    c = {}
    SC.cache[id] = c
    SC.send[id] = true
  end
  return c
end
function SC.vis(id, vis)
  local c = SC.desc(id)
  local want = vis and true or false
  if (c.visible and true or false) ~= want then
    c.visible = want
    SC.send[id] = true
  end
end
function SC.set(id, px, py, pz, rx, ry, rz, sx, sy, sz)
  local c, ch = SC.desc(id), false
  if px then
    local p = c.pos
    if not p then
      c.pos = { px, py, pz }
      ch = true
    elseif p[1] < px - 1e-4 or p[1] > px + 1e-4 or p[2] < py - 1e-4 or p[2] > py + 1e-4 or p[3] < pz - 1e-4 or p[3] > pz + 1e-4 then
      p[1], p[2], p[3] = px, py, pz
      ch = true
    end
  end
  if rx then
    local r = c.rot
    if not r then
      c.rot = { rx, ry, rz }
      ch = true
    elseif r[1] < rx - 1e-4 or r[1] > rx + 1e-4 or r[2] < ry - 1e-4 or r[2] > ry + 1e-4 or r[3] < rz - 1e-4 or r[3] > rz + 1e-4 then
      r[1], r[2], r[3] = rx, ry, rz
      ch = true
    end
  end
  if sx then
    local s = c.scale
    if not s then
      c.scale = { sx, sy, sz }
      ch = true
    elseif s[1] < sx - 1e-4 or s[1] > sx + 1e-4 or s[2] < sy - 1e-4 or s[2] > sy + 1e-4 or s[3] < sz - 1e-4 or s[3] > sz + 1e-4 then
      s[1], s[2], s[3] = sx, sy, sz
      ch = true
    end
  end
  if ch then SC.send[id] = true end
end
function SC.model(id, model)
  local c = SC.desc(id)
  if c.model ~= model then
    c.model = model
    SC.send[id] = true
  end
end
function SC.mat(id, color, unlit)
  local c, want = SC.desc(id), unlit and true or false
  local m = c.material
  if not m then
    c.material = { color = color, unlit = want }
    SC.send[id] = true
  elseif m.color ~= color or (m.unlit and true or false) ~= want then
    m.color, m.unlit = color, want
    SC.send[id] = true
  end
end
-- ---------- US Apache gunship (AI only, nobody can fly it) ----------
-- A global table on purpose: this script sits at Lua's limit of 200 locals.
-- It patrols the objectives the US does not own, hunts RU soldiers with its chain gun and RU tanks with rockets.
HELI = HELI or {}
HELI.team, HELI.name = "us", "APACHE"

function HELI.reset()
  local H = HELI
  local f = FLAGS[1]
  H.x, H.z = cw(f.cx), cw(f.cz)
  H.y = groundY(H.x, H.z) + 40
  H.yaw, H.vx, H.vz = 270, 0, 0
  H.pitch, H.roll, H.spin, H.tspin, H.t = 0, 0, 0, 0, 0
  H.tgt, H.vis, H.lost = nil, false, 0
  H.scanT, H.gunCd, H.burst, H.burstPause, H.rocketCd = 0.5, 0, 0, 0, 5
  H.probeT, H.top, H.orb = 0, 0, random() * 6.28
  H.salvo, H.salvoT, H.pilot = 0, 0, false
  H.wp, H.hold = nil, 2
end

function HELI.pickWp()
  local list = {}
  for _, f in ipairs(FLAGS) do
    if f.owner ~= "us" then list[#list + 1] = f end
  end
  if #list == 0 then list = FLAGS end
  local f = list[random(#list)]
  HELI.wp = { cw(f.cx) + (random() - 0.5) * 30, cw(f.cz) + (random() - 0.5) * 30 }
  HELI.hold = 3 + random() * 4
end

-- highest solid point under and ahead of the helicopter, so it climbs over towers
function HELI.clear(self)
  local H = self or HELI
  local WX, WZ = GW * CELL, GH * CELL
  local sp = sqrt(H.vx * H.vx + H.vz * H.vz)
  local ux, uz = 0, -1
  if sp > 0.5 then ux, uz = H.vx / sp, H.vz / sp end
  local top = 0
  local function col(px, pz)
    px, pz = clamp(px, 2, WX - 2), clamp(pz, 2, WZ - 2)
    local y, g = 110, groundY(px, pz) + 2
    while y > g do
      if wallPoint(px, y, pz) then break end
      y = y - 3
    end
    if y > top then top = y end
  end
  for _, dd in ipairs({ 0, 10, 22, 36 }) do col(H.x + ux * dd, H.z + uz * dd) end
  col(H.x - uz * 8, H.z + ux * 8)
  col(H.x + uz * 8, H.z - ux * 8)
  return top
end

function HELI.scan()
  local H = HELI
  local hx, hy, hz = H.x, H.y + 1.5, H.z
  if H.tgt and not H.tgt.alive then H.tgt = nil end
  local t = H.tgt
  if t then
    local dx, dz = t.x - H.x, t.z - H.z
    if sqrt(dx * dx + dz * dz) < 130 and los(hx, hy, hz, t.x, (t.y or 0) + (t.isTank and 1.5 or 1.0), t.z) then
      H.vis, H.lost = true, 0
      return
    end
  end
  H.vis = false
  local best, bd = nil, 1e9
  local function try(e, ey, range)
    local dx, dz = e.x - H.x, e.z - H.z
    local d = sqrt(dx * dx + dz * dz)
    if d < bd and d < range and los(hx, hy, hz, e.x, (e.y or 0) + ey, e.z) then best, bd = e, d end
  end
  for _, e in ipairs(BOTS) do
    if e.alive and e.team == "ru" and not e.mount and (e.prot or 0) <= 0 then try(e, 1.0, 120) end
  end
  for _, tk in ipairs(TANKS) do
    if tk.alive and tk.team == "ru" then try(tk, 1.5, 140) end
  end
  if best then
    H.tgt, H.vis, H.lost = best, true, 0
  elseif t then
    H.lost = H.lost + 0.5
    if H.lost > 4 then H.tgt = nil end
  end
end

-- one rocket of the salvo, from the left and right pods in turn
function HELI.launch(t)
  local H = HELI
  local k = 5 - H.salvo                 -- 1..4
  local side = (k % 2 == 1) and -2.36 or 2.36
  local a = rad(H.yaw)
  local sa, ca = sin(a), cos(a)
  local mx, my, mz = H.x + ca * side - sa * 1.9, H.y + 1.35, H.z - sa * side - ca * 1.9
  local d = sqrt((t.x - mx) ^ 2 + (t.z - mz) ^ 2)
  local ex, ez = t.x - mx + (random() - 0.5) * 1.6, t.z - mz + (random() - 0.5) * 1.6
  local ey = (t.y or 0) + 1.6 - my + 0.5 * (d / 34) ^ 2
  local len = sqrt(ex * ex + ey * ey + ez * ez)
  fireRocket(H, mx, my, mz, ex / len, ey / len, ez / len)
  local r = RK[#RK]
  r.heli = true
  RKFX.start(r, k)
  H.salvo, H.salvoT = H.salvo - 1, 0.18
end

-- ---------- kill streak: you fly the Apache (10 kills in one life, offered when you die) ----------
HELI.STREAK, HELI.TIME = 10, 45

function HELI.deploy()
  local h = HELI
  if PL.mount then dismountTank(PL) end
  if not PL.alive then respawnPlayer() end
  PL.hp, PL.alive, PL.prot, PL.scoped, PL.reload, PL.deadT = 100, true, 0, false, 0, 0
  S.heliReady = false
  PL.fly, PL.pitch = true, -12
  h.pilot, h.left = true, h.TIME
  AA.rearm(h, 4)
  h.x, h.z = clamp(PL.x, 14, GW * CELL - 14), clamp(PL.z, 14, GH * CELL - 14)
  h.y = min(groundY(h.x, h.z) + 22, 120)
  h.yaw, h.vx, h.vz, h.pitch, h.roll = PL.yaw, 0, 0, 0, 0
  h.tgt, h.vis, h.salvo, h.salvoT, h.gunCd, h.rocketCd, h.probeT, h.top = nil, false, 0, 0, 0, 1, 0, 0
  U.fire, U.mg = nil, nil
  banner("APACHE DEPLOYED", "#8fe0ff", 3)
  tone(520, 200, 0.15, "square")
end

-- back on foot; the AI takes the machine over again
function HELI.endFlight()
  local h = HELI
  if not h.pilot or h.down then return end
  h.pilot, h.salvo = false, 0
  h.tgt, h.wp, h.hold, h.rocketCd = nil, nil, 2, 5
  U.fire = nil
  respawnPlayer()
end

-- chase camera behind and above, turning with your aim: position, then view direction
function HELI.cam()
  local h = HELI
  local yw, p = rad(PL.yaw), rad(PL.pitch)
  local dx, dy, dz = -sin(yw) * cos(p), sin(p), -cos(yw) * cos(p)
  local cx, cz = h.x - dx * 17, h.z - dz * 17
  local floorY = groundY(clamp(cx, 2, GW * CELL - 2), clamp(cz, 2, GH * CELL - 2)) + 2
  return cx, max(h.y + 10.9 - dy * 17, floorY), cz, dx, dy, dz
end

-- what the crosshair is on: the first soldier, wall or ground along the camera ray
function HELI.aim()
  local cx, cy, cz, dx, dy, dz = HELI.cam()
  local best, bt, d = nil, 100, 18
  while d < bt do
    local x, y, z = cx + dx * d, cy + dy * d, cz + dz * d
    if y < groundY(x, z) or wallPoint(x, y, z) then bt = d else d = d + 1.2 end
  end
  for _, e in ipairs(BOTS) do
    if e.alive and e.team == "ru" and not e.mount and (e.prot or 0) <= 0 then
      local ex, ey, ez = e.x - cx, (e.y or 0) + 1.0 - cy, e.z - cz
      local along = ex * dx + ey * dy + ez * dz
      if along > 18 and along < bt + 2 and (ex - dx * along) ^ 2 + (ey - dy * along) ^ 2 + (ez - dz * along) ^ 2 < 3.2 then
        best, bt = e, along
      end
    end
  end
  return cx + dx * bt, cy + dy * bt, cz + dz * bt, best
end

function HELI.playerRockets()
  local h = HELI
  if not h.pilot or h.down or h.rocketCd > 0 then return end
  local ax, ay, az = HELI.aim()
  h.aimAt = { x = ax, y = ay - 1.6, z = az }
  h.salvo, h.salvoT, h.rocketCd = 4, 0, 5
end

function HELI.fly(dt)
  local h = HELI
  h.left = h.left - dt
  if h.left <= 0 then
    HELI.endFlight()
    banner("APACHE GONE - BACK ON FOOT", "#ffd84a", 3)
    return
  end
  PL.pitch = clamp(PL.pitch, -55, 25)
  -- stick: forward, back and strafe, relative to where you look
  local mx, my = U.move and U.sx or 0, U.move and U.sy or 0
  local a = rad(PL.yaw)
  local sa, ca = sin(a), cos(a)
  local k = min(1, dt * 1.8)
  h.vx = h.vx + ((sa * my + ca * mx) * 22 - h.vx) * k
  h.vz = h.vz + ((ca * my - sa * mx) * 22 - h.vz) * k
  h.x = clamp(h.x + h.vx * dt, 8, GW * CELL - 8)
  h.z = clamp(h.z + h.vz * dt, 8, GH * CELL - 8)
  local turn = clamp(angdiff(PL.yaw, h.yaw) * 4, -120, 120)
  h.yaw = (h.yaw + turn * dt) % 360
  local b = rad(h.yaw)
  local fwd, side = -h.vx * sin(b) - h.vz * cos(b), h.vx * cos(b) - h.vz * sin(b)
  h.pitch = lerp(h.pitch, -clamp(fwd * 0.45, -8, 10), min(1, dt * 3))
  h.roll = lerp(h.roll, clamp(turn * 0.1 - side * 0.5, -14, 14), min(1, dt * 3))
  -- height is automatic: over the ground, climbing over buildings
  h.probeT = h.probeT - dt
  if h.probeT <= 0 then h.probeT = 0.2; h.top = HELI.clear() end
  local des = min(max(groundY(h.x, h.z) + 22, h.top + 5), 120)
  h.y = h.y + clamp((des - h.y) * 1.2, -8, 14) * dt
  -- weapons
  h.gunCd, h.rocketCd = h.gunCd - dt, h.rocketCd - dt
  if U.fire and h.gunCd <= 0 then
    h.gunCd = 0.1
    local ax, ay, az, e = HELI.aim()
    local gx, gy, gz = h.x - sin(b) * 7.9, h.y + 1.05, h.z - cos(b) * 7.9
    spark(gx, gy, gz, 0.5, "#ffe08a", 0.06)
    spark(ax, ay, az, 0.3, "#ffd27a", 0.08)
    sfx(190, 40, 0.18, "noise", h.x, h.z)
    if e and los(gx, gy, gz, e.x, (e.y or 0) + 1.0, e.z) then
      PL.hitMark, PL.hitMarkKill = 0.12, hurt(e, 22, h, false) and true or false
    end
  end
  if h.salvo > 0 then
    h.salvoT = h.salvoT - dt
    if h.salvoT <= 0 then HELI.launch(h.aimAt) end
  end
end

function HELI.update(dt)
  local H = HELI
  if not H.x or S.over then return end
  H.t = H.t + dt
  if AA.flight(H, dt) then return end
  if H.pilot then HELI.fly(dt); return end
  H.scanT = H.scanT - dt
  if H.scanT <= 0 then H.scanT = 0.5; HELI.scan() end
  local WX, WZ = GW * CELL, GH * CELL

  -- where to fly
  local t = H.tgt
  local gx, gz
  if t then
    H.orb = H.orb + 0.28 * dt
    gx, gz = t.x + cos(H.orb) * 48, t.z + sin(H.orb) * 48
  else
    if not H.wp then HELI.pickWp() end
    gx, gz = H.wp[1], H.wp[2]
    if (gx - H.x) ^ 2 + (gz - H.z) ^ 2 < 144 then
      H.hold = H.hold - dt
      if H.hold <= 0 then HELI.pickWp(); gx, gz = H.wp[1], H.wp[2] end
    end
  end
  gx, gz = clamp(gx, 14, WX - 14), clamp(gz, 14, WZ - 14)
  local dx, dz = gx - H.x, gz - H.z
  local dist = sqrt(dx * dx + dz * dz)
  local sp = min(t and 13 or 16, dist * 0.6)
  local wvx, wvz = 0, 0
  if dist > 0.5 then wvx, wvz = dx / dist * sp, dz / dist * sp end
  local k = min(1, dt * 0.9)
  H.vx, H.vz = H.vx + (wvx - H.vx) * k, H.vz + (wvz - H.vz) * k
  H.x, H.z = clamp(H.x + H.vx * dt, 8, WX - 8), clamp(H.z + H.vz * dt, 8, WZ - 8)
  local speed = sqrt(H.vx * H.vx + H.vz * H.vz)

  -- facing, bank and nose-down lean
  local want = H.yaw
  if t and H.vis then want = deg(atan(-(t.x - H.x), -(t.z - H.z))) % 360
  elseif speed > 2 then want = deg(atan(-H.vx, -H.vz)) % 360 end
  local turn = clamp(angdiff(want, H.yaw) * 2.0, -70, 70)
  H.yaw = (H.yaw + turn * dt) % 360
  H.roll = lerp(H.roll, clamp(turn * 0.18, -14, 14), min(1, dt * 3))
  H.pitch = lerp(H.pitch, -clamp(speed * 0.5, 0, 8), min(1, dt * 2))

  -- height: cruise over the ground, climb over buildings ahead
  H.probeT = H.probeT - dt
  if H.probeT <= 0 then H.probeT = 0.2; H.top = HELI.clear() end
  local des = min(max(groundY(H.x, H.z) + (t and 24 or 28), H.top + 5), 120)
  H.y = H.y + clamp((des - H.y) * 0.8, -5, 8) * dt

  -- weapons
  H.gunCd, H.rocketCd = H.gunCd - dt, H.rocketCd - dt
  if H.burstPause > 0 then H.burstPause = H.burstPause - dt end
  if t and H.vis then
    local tdx, tdz = t.x - H.x, t.z - H.z
    local d = sqrt(tdx * tdx + tdz * tdz)
    local aimed = abs(angdiff(deg(atan(-tdx, -tdz)) % 360, H.yaw)) < 20
    if aimed and d < 125 then
      local a = rad(H.yaw)
      local mx, my, mz = H.x - sin(a) * 7.9, H.y + 1.05, H.z - cos(a) * 7.9   -- chin gun muzzle
      if t.isTank then
        if H.rocketCd <= 0 and d > 25 then
          H.rocketCd = 8 + random() * 3
          H.salvo, H.salvoT = 4, 0
        end
      elseif H.gunCd <= 0 and H.burstPause <= 0 then
        H.gunCd = 0.09
        H.burst = H.burst + 1
        if H.burst >= 12 then H.burst, H.burstPause = 0, 1.2 end
        spark(mx, my, mz, 0.5, "#ffe08a", 0.06)
        sfx(190, 40, 0.18, "noise", H.x, H.z)
        if random() < clamp(0.5 - d * 0.003, 0.12, 0.4) then
          hurt(t, 12, H, false)
          spark(t.x, (t.y or 0) + 1.0, t.z, 0.3, "#ffd27a", 0.08)
        end
      end
    end
  end
  if (H.salvo or 0) > 0 then
    H.salvoT = H.salvoT - dt
    if not (t and t.alive and t.isTank and H.vis) then H.salvo = 0
    elseif H.salvoT <= 0 then HELI.launch(t) end
  end
end

function HELI.push(dt, ex, ey, ez)
  local H = HELI
  if not H.x then return end
  if (H.wreck or 0) > 0 then AA.hide(H); return end
  H.spin = (H.spin + 1000 * dt) % 360
  H.tspin = (H.tspin + 1500 * dt) % 360
  local a = rad(H.yaw)
  local sa, ca = sin(a), cos(a)
  local by = H.y + 2.4 + sin(H.t * 1.7) * 0.15
  local hx, hz = H.x - sa * 2.5, H.z - ca * 2.5            -- main rotor hub, 2.5 m ahead of the middle
  SC.vis("apache", true)
  SC.vis("apache_rotor", true)
  SC.vis("apache_tail", true)
  SC.vis("apache_dot", not H.pilot)
  SC.set("apache", H.x, by, H.z, H.pitch, H.yaw, H.roll)
  SC.set("apache_rotor", hx, by + 2.35, hz, 0, H.spin, 0)
  SC.set("apache_tail", H.x - ca * 0.4 + sa * 6.3, by + 1.7, H.z + sa * 0.4 + ca * 6.3, H.tspin, H.yaw, 0)
  local dd = sqrt((H.x - ex) ^ 2 + (by - ey) ^ 2 + (H.z - ez) ^ 2)
  local s = clamp(dd * 0.012, 0.7, 3.0)                   -- bigger far away so the dot stays visible
  SC.set("apache_dot", hx, by + 4.9, hz, nil, nil, nil, s, s, s)
  SC.mat("apache_dot", "#2f8bff", true)
end

-- ---------- RU Ka-52 Alligator (AI only) ----------
-- Patrols the objectives RU does not own, hunts US soldiers and the player with the cannon, US armour with rockets.
KA = KA or {}
KA.team, KA.name = "ru", "KA-52"

function KA.reset()
  local c = RU_SPAWN[1]
  KA.x, KA.z = cw(c[1]), cw(c[2])
  KA.y = groundY(KA.x, KA.z) + 46
  KA.yaw, KA.vx, KA.vz = 90, 0, 0
  KA.pitch, KA.roll, KA.spin, KA.t, KA.orb = 0, 0, 0, 0, random() * 6.28
  KA.tgt, KA.vis, KA.lost = nil, false, 0
  KA.scanT, KA.gunCd, KA.burst, KA.pause, KA.rocketCd = 1, 0, 0, 0, 10
  KA.salvo, KA.salvoT, KA.probeT, KA.top = 0, 0, 0, 0
  KA.wp, KA.hold = nil, 2
end

function KA.valid(e)
  if not e.alive then return false end
  if e.isTank then return true end
  if e.mount or (e.prot or 0) > 0 then return false end
  if e.isPlayer and (PL.fly or TANK.driven or TANK4.driven) then return false end
  return true
end

function KA.scan()
  local hx, hy, hz = KA.x, KA.y + 1.5, KA.z
  local best, bd = nil, 1e9
  local function try(e, ey, range)
    if not KA.valid(e) then return end
    local dx, dz = e.x - KA.x, e.z - KA.z
    local d = sqrt(dx * dx + dz * dz)
    if d < bd and d < range and los(hx, hy, hz, e.x, (e.y or 0) + ey, e.z) then best, bd = e, d end
  end
  local t = KA.tgt
  if t and not KA.valid(t) then KA.tgt, t = nil, nil end
  if t then
    try(t, t.isTank and 1.5 or 1.0, 130)
    if best then KA.vis, KA.lost = true, 0; return end
  end
  KA.vis = false
  for _, e in ipairs(BOTS) do
    if e.team == "us" then try(e, 1.0, 120) end
  end
  try(PL, 1.0, 120)
  for _, tk in ipairs(TANKS) do
    if tk.team == "us" then try(tk, 1.5, 140) end
  end
  if best then
    KA.tgt, KA.vis, KA.lost = best, true, 0
  elseif t then
    KA.lost = KA.lost + 0.5
    if KA.lost > 4 then KA.tgt = nil end
  end
end

-- one rocket from the left and right pods in turn
function KA.launch(t)
  local k = 5 - KA.salvo
  local side = (k % 2 == 1) and -2.2 or 2.2
  local a = rad(KA.yaw)
  local sa, ca = sin(a), cos(a)
  local mx, my, mz = KA.x + ca * side - sa * 1.6, KA.y + 1.8, KA.z - sa * side - ca * 1.6
  local d = sqrt((t.x - mx) ^ 2 + (t.z - mz) ^ 2)
  local ex, ez = t.x - mx + (random() - 0.5) * 1.6, t.z - mz + (random() - 0.5) * 1.6
  local ey = (t.y or 0) + 1.6 - my + 0.5 * (d / 34) ^ 2
  local len = sqrt(ex * ex + ey * ey + ez * ez)
  fireRocket(KA, mx, my, mz, ex / len, ey / len, ez / len)
  local r = RK[#RK]
  r.heli = true
  RKFX.start(r, k + 4)
  KA.salvo, KA.salvoT = KA.salvo - 1, 0.18
end

function KA.update(dt)
  if not KA.x or S.over then return end
  KA.t = KA.t + dt
  if AA.flight(KA, dt) then return end
  KA.scanT = KA.scanT - dt
  if KA.scanT <= 0 then KA.scanT = 0.5; KA.scan() end
  local WX, WZ = GW * CELL, GH * CELL
  local t = KA.tgt
  local gx, gz
  if t then
    KA.orb = KA.orb - 0.28 * dt
    gx, gz = t.x + cos(KA.orb) * 52, t.z + sin(KA.orb) * 52
  else
    local near = KA.wp and (KA.wp[1] - KA.x) ^ 2 + (KA.wp[2] - KA.z) ^ 2 < 144
    if near then KA.hold = KA.hold - dt end
    if not KA.wp or (near and KA.hold <= 0) then
      local list = {}
      for _, f in ipairs(FLAGS) do
        if f.owner ~= "ru" then list[#list + 1] = f end
      end
      if #list == 0 then list = FLAGS end
      local f = list[random(#list)]
      KA.wp = { cw(f.cx) + (random() - 0.5) * 30, cw(f.cz) + (random() - 0.5) * 30 }
      KA.hold = 3 + random() * 4
    end
    gx, gz = KA.wp[1], KA.wp[2]
  end
  gx, gz = clamp(gx, 14, WX - 14), clamp(gz, 14, WZ - 14)
  local dx, dz = gx - KA.x, gz - KA.z
  local dist = sqrt(dx * dx + dz * dz)
  local sp = min(t and 13 or 16, dist * 0.6)
  local wvx, wvz = 0, 0
  if dist > 0.5 then wvx, wvz = dx / dist * sp, dz / dist * sp end
  local k = min(1, dt * 0.9)
  KA.vx, KA.vz = KA.vx + (wvx - KA.vx) * k, KA.vz + (wvz - KA.vz) * k
  KA.x, KA.z = clamp(KA.x + KA.vx * dt, 8, WX - 8), clamp(KA.z + KA.vz * dt, 8, WZ - 8)
  local speed = sqrt(KA.vx * KA.vx + KA.vz * KA.vz)
  local want = KA.yaw
  if t and KA.vis then want = deg(atan(-(t.x - KA.x), -(t.z - KA.z))) % 360
  elseif speed > 2 then want = deg(atan(-KA.vx, -KA.vz)) % 360 end
  local turn = clamp(angdiff(want, KA.yaw) * 2.0, -70, 70)
  KA.yaw = (KA.yaw + turn * dt) % 360
  KA.roll = lerp(KA.roll, clamp(turn * 0.18, -14, 14), min(1, dt * 3))
  KA.pitch = lerp(KA.pitch, -clamp(speed * 0.5, 0, 8), min(1, dt * 2))
  KA.probeT = KA.probeT - dt
  if KA.probeT <= 0 then KA.probeT = 0.2; KA.top = HELI.clear(KA) end
  local des = min(max(groundY(KA.x, KA.z) + (t and 27 or 32), KA.top + 6), 122)
  KA.y = KA.y + clamp((des - KA.y) * 0.8, -5, 8) * dt

  KA.gunCd, KA.rocketCd = KA.gunCd - dt, KA.rocketCd - dt
  if KA.pause > 0 then KA.pause = KA.pause - dt end
  if (S.prep or 0) > 0 then return end
  if t and KA.vis and KA.valid(t) then
    local tdx, tdz = t.x - KA.x, t.z - KA.z
    local d = sqrt(tdx * tdx + tdz * tdz)
    local aimed = abs(angdiff(deg(atan(-tdx, -tdz)) % 360, KA.yaw)) < 20
    if aimed and d < 125 then
      local a = rad(KA.yaw)
      local sa, ca = sin(a), cos(a)
      local mx, my, mz = KA.x + ca * 1.1 - sa * 5.1, KA.y + 1.95, KA.z - sa * 1.1 - ca * 5.1
      if t.isTank then
        if KA.rocketCd <= 0 and d > 25 then KA.rocketCd, KA.salvo, KA.salvoT = 9 + random() * 3, 4, 0 end
      elseif KA.gunCd <= 0 and KA.pause <= 0 then
        KA.gunCd = 0.11
        KA.burst = KA.burst + 1
        if KA.burst >= 10 then KA.burst, KA.pause = 0, 1.5 end
        spark(mx, my, mz, 0.6, "#ffb04a", 0.06)
        sfx(150, 50, 0.2, "noise", KA.x, KA.z)
        if random() < clamp(0.5 - d * 0.003, 0.12, 0.4) then
          hurt(t, t.isPlayer and 7 or 12, KA, false)
          spark(t.x, (t.y or 0) + 1.0, t.z, 0.3, "#ffd27a", 0.08)
        end
      end
    end
  end
  if KA.salvo > 0 then
    KA.salvoT = KA.salvoT - dt
    if not (t and t.alive and t.isTank and KA.vis) then KA.salvo = 0
    elseif KA.salvoT <= 0 then KA.launch(t) end
  end
end

function KA.push(dt, ex, ey, ez)
  if not KA.x then return end
  if (KA.wreck or 0) > 0 then AA.hide(KA); return end
  KA.spin = (KA.spin + 1000 * dt) % 360
  local a = rad(KA.yaw)
  local sa, ca = sin(a), cos(a)
  local by = KA.y + 2.4 + sin(KA.t * 1.7 + 2) * 0.15
  local p, q = rad(KA.pitch), rad(KA.roll)
  SC.vis("ka52", true)
  SC.set("ka52", KA.x, by, KA.z, KA.pitch, KA.yaw, KA.roll)
  -- both rotors sit on the mast, 1 m ahead of the middle, and follow its lean
  local function rotor(id, h, spin)
    local f, up, sd = cos(p) - h * sin(p), h * cos(p) * cos(q) + sin(p), -h * sin(q)
    SC.vis(id, true)
    SC.set(id, KA.x - sa * f + ca * sd, by + up, KA.z - ca * f - sa * sd, 0, spin, 0)
  end
  rotor("ka52_rot1", 2.5, KA.spin)
  rotor("ka52_rot2", 3.75, (45 - KA.spin) % 360)
  local dd = sqrt((KA.x - ex) ^ 2 + (by - ey) ^ 2 + (KA.z - ez) ^ 2)
  local s = clamp(dd * 0.012, 0.7, 3.0)
  SC.vis("ka52_dot", true)
  SC.set("ka52_dot", KA.x, by + 5.6, KA.z, nil, nil, nil, s, s, s)
  SC.mat("ka52_dot", "#ff3b30", true)
end

-- ---------- navmesh bots (kb.nav, beta 73) ----------
-- Walkable ground plus every solid cell as a box, baked on a background thread. BRAIN.repath asks this first and falls back
-- to the grid search while it bakes or when a search fails. Global on purpose (200-locals limit).
NAVB = { h = nil, ready = false, tick = 0, finds = 0, miss = 0, ms = 0, maxMs = 0, snapped = 0, why = {},
         top = { ["#"] = 6.5, W = 6.5, c = 1.2, b = 1.0, T = 5, R = 6.5, u = 0.9, H = 90, J = 16 } }

function NAVB.free()
  if NAVB.h and kb.nav then pcall(kb.nav.destroy, NAVB.h) end
  NAVB.h, NAVB.ready, NAVB.tick = nil, false, 0
end

function NAVB.build()
  NAVB.free()
  NAVB.finds, NAVB.miss, NAVB.ms, NAVB.maxMs = 0, 0, 0, 0
  NAVB.snapped, NAVB.why = 0, {}
  if not (kb.supports and kb.supports("nav") and kb.nav) then
    kb.log("block_front: nav off (needs beta 73 or newer), bots use the grid search")
    return
  end
  local okc, h = pcall(kb.nav.create, { cell = 0.5, radius = 0.4, height = 1.8, climb = 0.5, slope = 50 })
  if not okc or type(h) ~= "number" then
    kb.log("block_front: nav create failed, bots use the grid search")
    return
  end
  local mw, mh = GW * CELL, GH * CELL
  local verts, idx = {}, {}
  if TERR.on then
    local step = CELL * 2
    local nx, nz = floor(mw / step), floor(mh / step)
    for j = 0, nz do
      for i = 0, nx do
        local k = #verts
        verts[k + 1], verts[k + 2], verts[k + 3] = i * step, groundY(min(i * step, mw - 0.01), min(j * step, mh - 0.01)), j * step
      end
    end
    local row = nx + 1
    for j = 0, nz - 1 do
      for i = 0, nx - 1 do
        local a = j * row + i
        local b, c, d = a + row, a + 1, a + row + 1
        local k = #idx
        idx[k + 1], idx[k + 2], idx[k + 3], idx[k + 4], idx[k + 5], idx[k + 6] = a, b, c, b, d, c
      end
    end
  else
    verts = { 0, 0, 0, 0, 0, mh, mw, 0, 0, mw, 0, mh }
    idx = { 0, 1, 2, 1, 3, 2 }
  end
  -- solid cells in a row that share a kind become one box
  local boxes = {}
  for z = 1, GH do
    local row = MAPT[z]
    local x = 1
    while x <= GW do
      local c = row[x]
      local top = SOLIDC[c] and NAVB.top[c]
      if top then
        local x1 = x
        while x1 < GW and row[x1 + 1] == c do x1 = x1 + 1 end
        local cx, cz = (x - 1 + x1) * CELL / 2, (z - 0.5) * CELL
        local hy = (top + 0.5) / 2
        boxes[#boxes + 1] = { pos = { cx, groundY(cx, cz) - 0.5 + hy, cz }, size = { (x1 - x + 1) * CELL / 2, hy, CELL / 2 }, rot = { 0, 0, 0 } }
        x = x1 + 1
      else
        x = x + 1
      end
    end
  end
  local o1 = pcall(kb.nav.addMesh, h, { vertices = verts, indices = idx })
  local o2 = pcall(kb.nav.addBoxes, h, boxes)
  local o3, st = pcall(kb.nav.bake, h)
  if not (o1 and o2 and o3 and st) then
    kb.log("block_front: nav bake did not start, bots use the grid search")
    pcall(kb.nav.destroy, h)
    return
  end
  NAVB.h = h
  kb.log("block_front: nav baking in the background, " .. #boxes .. " boxes, " .. floor(#verts / 3) .. " ground points")
end

-- true once the navmesh is baked; checks the bake every 8th call
function NAVB.state()
  if NAVB.ready then return true end
  if not NAVB.h then return false end
  NAVB.tick = NAVB.tick + 1
  if NAVB.tick % 8 ~= 0 then return false end
  local ok, s = pcall(kb.nav.status, NAVB.h)
  if ok and type(s) == "table" then
    if s.state == "ready" then
      NAVB.ready = true
      kb.log("block_front: nav ready, bots walk the navmesh")
    elseif s.state == "failed" then
      kb.log("block_front: nav bake failed (" .. tostring(s.error) .. "), bots use the grid search")
      NAVB.free()
    end
  end
  return NAVB.ready
end

-- one navmesh search from (sx, sz) to (tx, tz); the pcall result
function NAVB.find(sx, sz, tx, tz)
  return pcall(kb.nav.find, NAVB.h, { sx, groundY(sx, sz), sz }, { tx, groundY(tx, tz), tz }, { extents = { 2, 6, 2 }, maxPoints = 48 })
end

-- the nearest walkable ground point within 10 m of (x, z), 3 m up and down so a roof is not taken; its x and z, or nil
function NAVB.snap(x, z)
  local ok, p = pcall(kb.nav.nearest, NAVB.h, { x, groundY(x, z), z }, { extents = { 10, 3, 10 } })
  if ok and type(p) == "table" and p[1] and p[3] then return p[1], p[3] end
  return nil
end

-- a search that ends in the grid fallback is counted with its reason; returns nil
function NAVB.fail(why)
  NAVB.miss = NAVB.miss + 1
  NAVB.why[why] = (NAVB.why[why] or 0) + 1
  return nil
end

function NAVB.report()
  local keys, parts = {}, {}
  for k in pairs(NAVB.why) do keys[#keys + 1] = k end
  table.sort(keys)
  for _, k in ipairs(keys) do parts[#parts + 1] = k .. " " .. NAVB.why[k] end
  kb.log(string.format("block_front: nav %d searches, avg %.2f ms, max %.1f ms, %d fell back to the grid (%s), %d rescued by snapping",
    NAVB.finds, NAVB.ms / NAVB.finds, NAVB.maxMs, NAVB.miss, #parts > 0 and table.concat(parts, ", ") or "-", NAVB.snapped))
end

-- path as { {x, z}, ... } without the start point, and whether the goal can be reached; nil lets the grid search take over.
-- A start or goal that sits off the walkable ground (inside a wall, under a tank) is moved to the nearest walkable point and the
-- search runs again. A snapped goal counts as not reached, so the bot picks another goal after this walk.
function NAVB.path(b, tx, tz)
  if not NAVB.state() then return nil end
  local sx, sz, snappedGoal, snapped = b.x, b.z, false, false
  local ok, r = NAVB.find(sx, sz, tx, tz)
  for _ = 1, 2 do
    if not (ok and type(r) == "table" and not r.points) then break end
    if r.error == "goal off navmesh" then
      local nx, nz = NAVB.snap(tx, tz)
      if not nx then break end
      tx, tz, snappedGoal = nx, nz, true
    elseif r.error == "start off navmesh" then
      local nx, nz = NAVB.snap(sx, sz)
      if not nx then break end
      sx, sz = nx, nz
    else
      break
    end
    snapped = true
    ok, r = NAVB.find(sx, sz, tx, tz)
  end
  if not ok or type(r) ~= "table" then return NAVB.fail("call failed") end
  NAVB.finds = NAVB.finds + 1
  local ms = r.ms or 0
  NAVB.ms = NAVB.ms + ms
  if ms > NAVB.maxMs then NAVB.maxMs = ms end
  if snapped and r.points then NAVB.snapped = NAVB.snapped + 1 end
  if NAVB.finds % 100 == 0 then NAVB.report() end
  local pts = r.points
  if not pts then return NAVB.fail(tostring(r.error or "no points")) end
  if #pts < 2 then return NAVB.fail("short path") end
  local out = {}
  for i = 2, #pts do out[#out + 1] = { pts[i][1], pts[i][3] } end
  return out, (r.reached ~= false) and not snappedGoal
end

-- ---------- bot brain: flank routes, zig-zag, spacing, pauses ----------
-- Global tables on purpose (200-locals limit).
BRAIN = {}
function BRAIN.plan(b, botGoal)
  local gx, gz = botGoal(b)
  local f = FLAGS[b.obji]
  if f and random() < 0.45 then      -- overwatch spot around the flag, not on top of it
    for _ = 1, 6 do
      local a, r = random() * 6.283, 9 + random() * 20
      local x, z = cw(f.cx) + cos(a) * r, cw(f.cz) + sin(a) * r
      if not blocked(x, z, 0.4) then gx, gz = x, z; break end
    end
  end
  b.goal, b.via, b.gi, b.planAt = { gx, gz }, nil, b.obji, (AA.clock or 0) + 22 + random() * 10
  local dx, dz = gx - b.x, gz - b.z
  local d = sqrt(dx * dx + dz * dz)
  if d > 28 and random() < 0.75 then   -- flank: go left or right of the straight line first
    local k = 0.35 + random() * 0.35
    local off = (12 + random() * min(40, d * 0.5)) * ((random() < 0.5) and -1 or 1)
    local x = clamp(b.x + dx * k - dz / d * off, 6, GW * CELL - 6)
    local z = clamp(b.z + dz * k + dx / d * off, 6, GH * CELL - 6)
    if not blocked(x, z, 0.5) then b.via = { x, z } end
  end
end

function BRAIN.repath(b, botGoal, grid)
  b.repath = 4 + random() * 3
  if not b.goal or b.gi ~= b.obji or (AA.clock or 0) > (b.planAt or 0) then BRAIN.plan(b, botGoal) end
  if b.via and (b.via[1] - b.x) ^ 2 + (b.via[2] - b.z) ^ 2 < 36 then b.via = nil end
  if not b.via and (b.goal[1] - b.x) ^ 2 + (b.goal[2] - b.z) ^ 2 < 9 then
    b.pause = 0.6 + random() * 2.2
    BRAIN.plan(b, botGoal)
  end
  local t = b.via or b.goal
  local np, reached = NAVB.path(b, t[1], t[2])   -- navmesh first (kb.nav), the grid below is the fallback
  if np then
    b.path, b.pi = np, 1
    if not reached then b.via, b.goal = nil, nil end   -- goal sits off the walkable ground: pick another next time
    return
  end
  if grid then
    local ok, path = pcall(function() return grid:find(b.x, b.z, t[1], t[2], { smooth = true }) end)
    if ok and path and #path > 0 then b.path, b.pi = path, 1; return end
    b.via, b.goal = nil, nil
  end
  b.path, b.pi = { { t[1], t[2] } }, 1
end

function BRAIN.steer(b, dx, dz, d, dt)
  if (b.pause or 0) > 0 then          -- stop and look around
    b.pause = b.pause - dt
    b.yaw = (b.yaw + ((b.id % 2 == 0) and 80 or -80) * dt) % 360
    return 0, 0, 0
  end
  b.gaitT = (b.gaitT or 0) - dt
  if b.gaitT <= 0 then
    b.gaitT = 1.5 + random() * 3.5
    local g = { 1, 1, 1.35, 0.7 }
    b.gait = g[random(4)]
    b.wa, b.wf = 0.25 + random() * 0.55, 0.12 + random() * 0.25
    if random() < 0.05 then b.pause = 0.5 + random() end
  end
  local mx, mz = dx, dz
  b.noWig = max(0, (b.noWig or 0) - dt)
  if d > 3 and b.noWig <= 0 then
    local w = sin(b.step * (b.wf or 0.2) + b.id * 1.7) * (b.wa or 0.4)
    local c, s = cos(w), sin(w)
    mx, mz = dx * c - dz * s + (b.sx or 0), dx * s + dz * c + (b.sz or 0)
    local l = sqrt(mx * mx + mz * mz)
    if l < 0.2 then mx, mz = dx, dz else mx, mz = mx / l, mz / l end
    if blocked(b.x + mx * 1.2, b.z + mz * 1.2, 0.3) then mx, mz, b.noWig = dx, dz, 1.2 end
  end
  return mx, mz, b.speed * (b.gait or 1)
end

-- push away from close teammates so squads fan out
function BRAIN.sep(b, bots)
  local sx, sz = 0, 0
  for _, o in ipairs(bots) do
    if o ~= b and o.alive and o.team == b.team then
      local dx, dz = b.x - o.x, b.z - o.z
      local d2 = dx * dx + dz * dz
      if d2 < 25 and d2 > 0.01 then
        local d = sqrt(d2)
        local k = (5 - d) / 5 / d
        sx, sz = sx + dx * k, sz + dz * k
      end
    end
  end
  b.sx, b.sz = clamp(sx * 0.9, -1, 1), clamp(sz * 0.9, -1, 1)
end

-- ---------- Stinger missiles, flares, helicopter crashes ----------
AA = { M = {}, F = {}, SLOTS = 5, LOCK = 1.3, BOT_LOCK = 1.7, lock = 0, tgt = nil, beep = 0, clock = 0, losT = 0, seen = false }

function AA.emit(id, p)
  if kb.supports and kb.supports("particles3d") then pcall(kb.scene, "world", { particles = { [id] = p } }) end
end
function AA.air(h) return h ~= nil and h.x ~= nil and not h.down and (h.wreck or 0) <= 0 end
function AA.enemy(team) if team == "us" then return KA end return HELI end

function AA.build(hidden, obj)
  for i = 1, AA.SLOTS do
    hidden(obj("aam" .. i, "aam", 0, -80, 0, 1, 1, 1))
    hidden(obj("aamf" .. i, "ball", 0, -80, 0, 0.5, 0.5, 0.5, "#ffb43a", { unlit = true }))
    hidden(obj("aamd" .. i, "ball", 0, -80, 0, 0.5, 0.5, 0.5, "#2f8bff", { unlit = true }))
  end
  for i = 1, 8 do hidden(obj("aafl" .. i, "ball", 0, -80, 0, 0.5, 0.5, 0.5, "#fff1b0", { unlit = true })) end
end

function AA.rearm(h, flares)
  h.down, h.wreck, h.flares, h.flareCd = nil, 0, flares, 0
  AA.emit("aas_" .. h.name, { on = false })
end

function AA.reset()
  for i = 1, AA.SLOTS do AA.emit("aat" .. i, { on = false }) end
  AA.emit("aawreck", { on = false })
  AA.M, AA.F, AA.lock, AA.tgt, AA.wreckT = {}, {}, 0, nil, nil
  AA.rearm(HELI, 3)
  AA.rearm(KA, 3)
end

function AA.launch(owner, h, x, y, z, dx, dy, dz)
  local used, slot = {}, nil
  for _, m in ipairs(AA.M) do used[m.slot] = true end
  for i = 1, AA.SLOTS do if not used[i] then slot = i; break end end
  if not slot then return false end
  -- kick up and to one side, then curve back onto the target
  local side = (random() < 0.5) and -1 or 1
  local px, pz = -dz, dx
  local l = sqrt(px * px + pz * pz)
  if l < 0.01 then px, pz = 1, 0 else px, pz = px / l, pz / l end
  local ux, uy, uz = dx + px * side * 0.55, dy + 0.35, dz + pz * side * 0.55
  l = sqrt(ux * ux + uy * uy + uz * uz)
  AA.M[#AA.M + 1] = { owner = owner, tgt = h, slot = slot, x = x, y = y, z = z, ux = ux / l, uy = uy / l, uz = uz / l,
                      side = side, t = 0, sp = 22 }
  AA.emit("aat" .. slot, { on = true, pos = { x, y, z }, rate = 75, life = { 1.3, 2.1 }, speed = { 0.1, 0.6 }, dir = { 0, 1, 0 },
    spread = 180, drag = 1.0, jitter = 0.3, size = { 0.45, 1.9 }, shape = "soft", max = 90,
    color = { 0.92, 0.92, 0.90, 0.85 }, colorEnd = { 0.55, 0.55, 0.55, 0 } })
  sfx(110, 600, 0.45, "noise", x, z)
  return true
end

-- returns done, hit the helicopter, hit a wall
function AA.step(m, dt)
  m.t = m.t + dt
  m.sp = min(52, m.sp + 22 * dt)
  local h = m.tgt
  local tx, ty, tz
  if m.flare then tx, ty, tz = m.flare.x, m.flare.y, m.flare.z
  elseif AA.air(h) then tx, ty, tz = h.x, h.y + 2.4, h.z end
  if tx then
    local dx, dy, dz = tx - m.x, ty - m.y, tz - m.z
    local d = sqrt(dx * dx + dy * dy + dz * dz)
    if d < 4 then return true, not m.flare end
    local wx, wy, wz = dx / d, dy / d, dz / d
    local far = clamp((d - 12) / 60, 0, 1)
    local c = max(0, 1 - m.t / 2.6) * far * 0.9 * m.side + sin(m.t * 6.5) * 0.22 * far
    wx, wy, wz = wx - wz * c, wy + max(0, 1 - m.t / 2.6) * far * 0.5 + cos(m.t * 5) * 0.08 * far, wz + wx * c
    local l = sqrt(wx * wx + wy * wy + wz * wz)
    local k = min(1, (2.0 + m.t * 1.3) * dt)
    m.ux, m.uy, m.uz = m.ux + (wx / l - m.ux) * k, m.uy + (wy / l - m.uy) * k, m.uz + (wz / l - m.uz) * k
    l = sqrt(m.ux * m.ux + m.uy * m.uy + m.uz * m.uz)
    m.ux, m.uy, m.uz = m.ux / l, m.uy / l, m.uz / l
  end
  local n = max(1, math.ceil(m.sp * dt / 1.2))
  local s = m.sp * dt / n
  for _ = 1, n do
    m.x, m.y, m.z = m.x + m.ux * s, m.y + m.uy * s, m.z + m.uz * s
    if not m.flare and AA.air(h) and (m.x - h.x) ^ 2 + (m.y - h.y - 2.4) ^ 2 + (m.z - h.z) ^ 2 < 16 then return true, true end
    if m.t > 0.3 and wallPoint(m.x, m.y, m.z) then return true, false, true end
  end
  return m.t > 10, false
end

function AA.shootDown(h, by)
  h.down = { t = 0, vy = 2, spin = 160 * ((random() < 0.5) and -1 or 1), by = by }
  h.salvo, h.tgt = 0, nil
  AA.emit("aas_" .. h.name, { on = true, pos = { h.x, h.y + 2.4, h.z }, rate = 40, life = { 1.2, 2.4 }, speed = { 0.5, 2 }, dir = { 0, 1, 0 },
    spread = 60, size = { 1, 3.5 }, color = { 0.08, 0.07, 0.06, 0.9 }, colorEnd = { 0.3, 0.3, 0.3, 0 }, shape = "soft", max = 90 })
  S.boom = { x = h.x, y = h.y + 2.4, z = h.z, t = 0, big = 1.6 }
  sfx(60, 900, 0.7, "noise", h.x, h.z)
  if by.team ~= h.team then teamPoints(by.team, 50) end
  if by.isPlayer then popup("HELICOPTER DOWN +50", "#ffd84a"); haptic("heavy") end
  feed(by.name .. "  shot down  " .. h.name, (by.team == "us") and "#8fc4ff" or "#ff8a7a")
  if h == HELI and h.pilot then
    U.fire = nil
    banner("WE ARE HIT! GOING DOWN!", "#ff3a2a", 3)
    haptic("heavy")
  end
end

function AA.crash(h)
  local by = h.down.by
  local x, z = h.x, h.z
  local y = groundY(x, z)
  local pilot = (h == HELI and h.pilot)
  local function dmg(e)
    if not e.alive or e.mount then return end
    local d = sqrt((e.x - x) ^ 2 + (e.z - z) ^ 2)
    if d < 14 then hurt(e, 220 * (1 - d / 14), by, false) end
  end
  for _, b in ipairs(BOTS) do dmg(b) end
  if not pilot then dmg(PL) end
  for _, tk in ipairs(TANKS) do
    if tk.alive and (tk.x - x) ^ 2 + (tk.z - z) ^ 2 < 81 then tk:hit(90, by) end
  end
  if blastMap then blastMap(x, z, true, 7) end
  S.boom = { x = x, y = y + 2, z = z, t = 0, big = 3.2 }
  S.shake = max(S.shake, clamp(1 - sqrt((PL.x - x) ^ 2 + (PL.z - z) ^ 2) / 60, 0, 1) * 1.6)
  pcall(ARTY.fx, x, y, z, 1)
  TSND.boom(x, y, z)
  sfx(35, 1400, 0.9, "noise", x, z)
  AA.emit("aas_" .. h.name, { on = false })
  AA.emit("aawreck", { on = true, pos = { x, y + 0.6, z }, rate = 20, life = { 2.5, 4 }, speed = { 1, 2.5 }, dir = { 0, 1, 0 },
    spread = 25, jitter = 1.2, size = { 1.2, 4 }, color = { 0.12, 0.08, 0.05, 0.85 }, colorEnd = { 0.25, 0.25, 0.25, 0 }, shape = "soft", max = 70 })
  AA.wreckT = 10
  h.down, h.wreck, h.vx, h.vz = nil, 30, 0, 0
  if pilot then
    h.pilot, U.fire = false, nil
    PL.fly, PL.x, PL.z, PL.y, PL.camY = nil, x, z, y, y + 6
    killEntity(PL, by, false)
  end
end

-- runs each frame for both helicopters; true = the normal AI / pilot code must not run
function AA.flight(h, dt)
  h.flareCd = max(0, (h.flareCd or 0) - dt)
  if (h.wreck or 0) > 0 then
    h.wreck = h.wreck - dt
    if h.wreck <= 0 then h.reset(); AA.rearm(h, 3) end
    return true
  end
  local f = h.down
  if not f then return false end
  f.t = f.t + dt
  f.vy = max(-14, f.vy - 8 * dt)
  f.spin = clamp(f.spin * (1 + 0.9 * dt), -650, 650)
  h.yaw = (h.yaw + f.spin * dt) % 360
  h.pitch, h.roll = sin(f.t * 8) * 18, sin(f.t * 6.3) * 28
  h.x = clamp(h.x + ((h.vx or 0) * 0.6 + sin(f.t * 4.5) * 9) * dt, 8, GW * CELL - 8)
  h.z = clamp(h.z + ((h.vz or 0) * 0.6 + cos(f.t * 4.5) * 9) * dt, 8, GH * CELL - 8)
  h.y = h.y + f.vy * dt
  AA.emit("aas_" .. h.name, { pos = { h.x, h.y + 3, h.z } })
  if random() < dt * 12 then spark(h.x + random() * 2 - 1, h.y + 2.5, h.z + random() * 2 - 1, 1.3, "#ff7a1a", 0.15) end
  if h.y <= groundY(h.x, h.z) or wallPoint(h.x, h.y + 1, h.z) or f.t > 8 then AA.crash(h) end
  return true
end

function AA.hide(h)
  local ids = (h == HELI) and { "apache", "apache_rotor", "apache_tail", "apache_dot" } or { "ka52", "ka52_rot1", "ka52_rot2", "ka52_dot" }
  for _, id in ipairs(ids) do SC.vis(id, false) end
end

function AA.flare(h)
  if not AA.air(h) or (h.flares or 0) <= 0 or (h.flareCd or 0) > 0 then return false end
  h.flares, h.flareCd = h.flares - 1, 2.5
  local a = rad(h.yaw)
  for i = 1, 8 do
    local sp = ((i % 2 == 0) and 1 or -1) * (5 + random() * 7)
    AA.F[i] = { x = h.x, y = h.y + 1.5, z = h.z, vx = cos(a) * sp, vy = -1 + random() * 4, vz = -sin(a) * sp, life = 1.8 + random() * 0.6 }
  end
  -- early flares fool a missile less than well-timed ones
  for _, m in ipairs(AA.M) do
    if m.tgt == h and not m.flare then
      local d2 = (m.x - h.x) ^ 2 + (m.y - h.y) ^ 2 + (m.z - h.z) ^ 2
      if random() < ((d2 < 4900) and 0.85 or 0.4) then m.flare = AA.F[random(8)] end
    end
  end
  AA.emit("aafx_" .. h.name, { pos = { h.x, h.y + 1.5, h.z }, rate = 0, burst = 30, life = { 0.8, 1.6 }, speed = { 4, 10 }, spread = 180,
    gravity = 4, size = { 0.3, 1 }, color = { 1, 0.9, 0.6, 1 }, colorEnd = { 1, 0.4, 0.1, 0 }, shape = "soft", max = 40 })
  sfx(900, 250, 0.25, "noise", h.x, h.z)
  return true
end

function AA.playerFlare()
  if not HELI.pilot then return end
  if AA.flare(HELI) then popup("FLARES OUT  " .. HELI.flares .. " LEFT", "#ffd84a") else tone(200, 80, 0.1, "square") end
end

function AA.playerFire()
  PL.cool = 0.5
  local h = AA.tgt
  if not (h and AA.lock >= AA.LOCK and AA.air(h)) then
    popup("NO LOCK - KEEP THE HELI IN YOUR SIGHT", "#ffd84a")
    tone(180, 90, 0.1, "square")
    return
  end
  local a, p = rad(PL.yaw), rad(PL.pitch)
  local dx, dy, dz = -sin(a) * cos(p), sin(p), -cos(a) * cos(p)
  if not AA.launch(PL, h, PL.x + dx * 1.2, (PL.y or 0) + EYE_H + dy * 1.2, PL.z + dz * 1.2, dx, dy, dz) then return end
  PL.ammo[PL.wi] = PL.ammo[PL.wi] - 1
  PL.recoil, PL.cool = 1, 1.5
  S.shake = max(S.shake, 0.35)
  haptic("heavy")
  AA.lock, AA.tgt = 0, nil
  if PL.res[PL.wi] > 0 then startReload() end
end

function AA.lockTick(dt, w)
  local h = AA.enemy(PL.team)
  local ok = PL.alive and not PL.mount and not PL.fly and not TANK.driven and not TANK4.driven
    and w.id == "stinger" and PL.ammo[PL.wi] > 0 and PL.reload <= 0 and AA.air(h)
  if ok then
    local a, p = rad(PL.yaw), rad(PL.pitch)
    local ey = (PL.y or 0) + EYE_H
    local dx, dy, dz = h.x - PL.x, h.y + 2.4 - ey, h.z - PL.z
    local d = sqrt(dx * dx + dy * dy + dz * dz)
    ok = d < 260 and d > 15 and (-dx * sin(a) * cos(p) + dy * sin(p) - dz * cos(a) * cos(p)) / d > cos(rad(9))
    AA.losT = AA.losT - dt
    if ok and AA.losT <= 0 then AA.losT, AA.seen = 0.25, los(PL.x, ey, PL.z, h.x, h.y + 2.4, h.z) end
    ok = ok and AA.seen
  end
  if not ok then AA.lock, AA.tgt = 0, nil; return end
  if AA.tgt ~= h then AA.tgt, AA.lock = h, 0 end
  AA.lock = min(AA.LOCK, AA.lock + dt)
  AA.beep = AA.beep - dt
  if AA.beep <= 0 then
    local full = AA.lock >= AA.LOCK
    AA.beep = full and 0.12 or 0.35
    tone(full and 1600 or 1100, full and 60 or 40, 0.08, "square")
  end
end

-- support bots: stop, shoulder the launcher, lock, fire. One shooter and one missile per team at a time.
function AA.botTick(b, dt)
  if not b.aa then return false end
  local h = AA.enemy(b.team)
  local function sees()
    return AA.air(h) and (h.x - b.x) ^ 2 + (h.z - b.z) ^ 2 < 28900
      and los(b.x, (b.y or 0) + 1.6, b.z, h.x, h.y + 2.4, h.z)
  end
  if b.aaT then
    if not AA.air(h) then b.aaT, b.aaCd = nil, 3; return false end
    local dx, dy, dz = h.x - b.x, h.y + 2.4 - (b.y or 0) - 1.7, h.z - b.z
    b.yaw = deg(atan(-dx, -dz)) % 360
    b.aaPitch = deg(atan(dy, sqrt(dx * dx + dz * dz)))
    b.aaT = b.aaT + dt
    if b.aaT >= AA.BOT_LOCK then
      if sees() then
        local l = sqrt(dx * dx + dy * dy + dz * dz)
        AA.launch(b, h, b.x, (b.y or 0) + 1.7, b.z, dx / l, dy / l, dz / l)
      end
      b.aaT, b.aaCd = nil, 15 + random() * 10
    end
    return true
  end
  b.aaCd = (b.aaCd or (4 + random() * 8)) - dt
  if b.aaCd <= 0 then
    b.aaCd = 1.5
    local busy = false
    for _, m in ipairs(AA.M) do if m.owner.team == b.team then busy = true end end
    for _, o in ipairs(BOTS) do if o.aaT and o.alive and o.team == b.team then busy = true end end
    if not busy and (S.prep or 0) <= 0 and sees() then b.aaT = 0 end
  end
  return false
end

function AA.update(dt, w)
  AA.clock = AA.clock + dt
  AA.lockTick(dt, w)
  for i = #AA.M, 1, -1 do
    local m = AA.M[i]
    local h = m.tgt
    -- AI pilots react once per missile
    if not m.noticed and AA.air(h) and (m.x - h.x) ^ 2 + (m.y - h.y) ^ 2 + (m.z - h.z) ^ 2 < 3600 then
      m.noticed = true
      if not (h == HELI and h.pilot) and random() < 0.75 then AA.flare(h) end
    end
    local done, struck, wall = AA.step(m, dt)
    AA.emit("aat" .. m.slot, { pos = { m.x - m.ux, m.y - m.uy, m.z - m.uz } })
    if done then
      AA.emit("aat" .. m.slot, { on = false })
      table.remove(AA.M, i)
      if struck and AA.air(h) then AA.shootDown(h, m.owner)
      elseif wall then explode({ x = m.x, y = m.y, z = m.z, owner = m.owner, rocket = true, ifv = true })
      else S.boom = { x = m.x, y = m.y, z = m.z, t = 0, big = 0.7 } end
    end
  end
  for _, f in pairs(AA.F) do
    if f.life > 0 then
      f.life = f.life - dt
      f.vy = f.vy - 7 * dt
      f.x, f.y, f.z = f.x + f.vx * dt, f.y + f.vy * dt, f.z + f.vz * dt
      f.vx, f.vz = f.vx * (1 - dt), f.vz * (1 - dt)
    end
  end
  if AA.wreckT then
    AA.wreckT = AA.wreckT - dt
    if AA.wreckT <= 0 then AA.wreckT = nil; AA.emit("aawreck", { on = false }) end
  end
end

function AA.push(dt, ex, ey, ez)
  local by = {}
  for _, m in ipairs(AA.M) do by[m.slot] = m end
  for i = 1, AA.SLOTS do
    local m = by[i]
    local id, fid, did = "aam" .. i, "aamf" .. i, "aamd" .. i
    SC.vis(id, m ~= nil); SC.vis(fid, m ~= nil); SC.vis(did, m ~= nil)
    if m then
      SC.set(id, m.x, m.y, m.z, deg(atan(m.uy, sqrt(m.ux * m.ux + m.uz * m.uz))), deg(atan(-m.ux, -m.uz)), (m.t * 220) % 360, 1.2, 1.2, 1.2)
      local f = 0.4 + random() * 0.35
      SC.set(fid, m.x - m.ux, m.y - m.uy, m.z - m.uz, 0, 0, 0, f, f, f)
      local s = clamp(sqrt((m.x - ex) ^ 2 + (m.y - ey) ^ 2 + (m.z - ez) ^ 2) * 0.011, 0.35, 2.6)
      SC.set(did, m.x, m.y + 0.5 + s * 0.7, m.z, nil, nil, nil, s, s, s)
      SC.mat(did, (m.owner.team == PL.team) and "#2f8bff" or "#ff3b30", true)
    end
  end
  for i = 1, 8 do
    local f, id = AA.F[i], "aafl" .. i
    local on = f ~= nil and f.life > 0
    SC.vis(id, on)
    if on then
      local s = 0.35 + random() * 0.4
      SC.set(id, f.x, f.y, f.z, nil, nil, nil, s, s, s)
    end
  end
end

-- world point to screen, for the lock box
function AA.proj(x, y, z, sw, sh)
  local a, p = rad(PL.yaw), rad(PL.pitch)
  local dx, dy, dz = x - PL.x, y - (PL.camY or EYE_H), z - PL.z
  local fwd = -dx * sin(a) * cos(p) + dy * sin(p) - dz * cos(a) * cos(p)
  if fwd < 1 then return nil end
  local right = dx * cos(a) - dz * sin(a)
  local up = dx * sin(a) * sin(p) + dy * cos(p) + dz * cos(a) * sin(p)
  local k = (sh / 2) / math.tan(rad(PL.fov or BASE_FOV) / 2)
  return sw / 2 + right / fwd * k, sh / 2 - up / fwd * k
end

function AA.inbound()
  if not HELI.pilot then return nil end
  local best = nil
  for _, m in ipairs(AA.M) do
    if m.tgt == HELI and not m.flare then
      local d = sqrt((m.x - HELI.x) ^ 2 + (m.y - HELI.y) ^ 2 + (m.z - HELI.z) ^ 2)
      if not best or d < best then best = d end
    end
  end
  return best
end

function AA.hudKey(w)
  local bx, by = 0, 0
  if AA.tgt then
    local x, y = AA.proj(AA.tgt.x, AA.tgt.y + 2.4, AA.tgt.z, 800, 380)
    if x then bx, by = floor(x / 3), floor(y / 3) end
  end
  local d = AA.inbound()
  return table.concat({ w.id, PL.alive and 1 or 0, PL.fly and 1 or 0, AA.tgt and floor(AA.lock * 8) or -1, bx, by,
    d and floor(d / 5) or -1, floor(AA.clock * 4) % 2 }, "~")
end

function AA.hud(sw, sh, w)
  local it = { { type = "circle", x = -10, y = -10, r = 1, color = "#000000", alpha = 0 } }
  local function add(o) it[#it + 1] = o end
  if w.id == "stinger" and PL.alive and not PL.fly and not PL.mount then
    if AA.tgt then
      local full = AA.lock >= AA.LOCK
      local col = full and "#ff3b30" or "#ffd84a"
      local x, y = AA.proj(AA.tgt.x, AA.tgt.y + 2.4, AA.tgt.z, sw, sh)
      if x then
        add({ type = "rect", x = x - 24, y = y - 24, w = 48, h = 48, color = col, stroke = 2 })
        add({ type = "rect", x = x - 24, y = y + 28, w = 48 * clamp(AA.lock / AA.LOCK, 0, 1), h = 4, color = col })
        add({ type = "text", x = x, y = y - 40, text = full and "LOCKED - FIRE" or "LOCKING...", size = 11, bold = true, center = true, color = col })
      end
    else
      add({ type = "text", x = sw / 2, y = sh - 82, text = "AIM AT AN ENEMY HELICOPTER", size = 10, center = true, color = "#ffffff", alpha = 0.7 })
    end
  end
  local d = AA.inbound()
  if d and floor(AA.clock * 4) % 2 == 0 then
    add({ type = "text", x = sw / 2, y = sh * 0.3, text = "MISSILE INBOUND  " .. floor(d) .. " m  -  FLARE!", size = 18, bold = true, center = true, color = "#ff3b30" })
  end
  return it
end

local function pushScene(dt)
  -- camera
  local ex, ey, ez = PL.x, PL.camY or EYE_H, PL.z
  local dv = TANK.driven and TANK or (TANK4.driven and TANK4 or nil)
  if dv then
    local ya = rad(PL.yaw)
    local cd = 9
    while cd > 2.5 and blocked(dv.x + sin(ya) * cd, dv.z + cos(ya) * cd, 0.3) do cd = cd - 1 end
    dv.camD = cd
    ex, ey, ez = dv.x + sin(ya) * cd, (dv.y or 0) + 4.6, dv.z + cos(ya) * cd
  end
  if PL.fly then ex, ey, ez = HELI.cam() end
  if PL.moving and PL.alive then ey = ey + sin(PL.bob or 0) * 0.04 end
  if S.shake > 0 then
    ex = ex + (random() - 0.5) * S.shake * 0.3
    ey = ey + (random() - 0.5) * S.shake * 0.3
    ez = ez + (random() - 0.5) * S.shake * 0.3
  end
  local w = weapon()
  local targetFov = BASE_FOV
  if PL.scoped and PL.alive then targetFov = w.zoomFov end
  PL.fov = lerp(PL.fov or BASE_FOV, targetFov, clamp(dt * 14, 0, 1))
  if abs(PL.fov - targetFov) < 0.05 then PL.fov = targetFov end
  local camPitch = PL.pitch
  if not PL.alive then camPitch = lerp(PL.pitch, 22, 0.2) end
  if DEPLOY.on then camPitch = -14 end

  -- view model (drawn at half size and half distance: same look, less poking into walls)
  local scopedSn = PL.scoped and (w.id == "sniper" or (MODS.sel[w.id] ~= nil and MODS.sel[w.id].sight == 3))
  local shown = {}
  if PL.alive and not scopedSn and not dv and not PL.mount and not PL.fly then
    if w.id == "m4" then shown = { "vm_m4", "vm_hands" }
    elseif w.id == "ak74" then shown = { "vm_ak", "vm_hands" }
    elseif w.id == "glock" then shown = { "vm_glock" }
    elseif w.id == "sniper" then shown = { "vm_sniper" }
    elseif w.id == "stinger" then shown = { "vm_stinger" }
    else shown = { "vm_tube" } end
  end
  for _, id in ipairs(SC.vm) do SC.vis(id, false) end
  if #shown > 0 then
    local a, p = rad(PL.yaw), rad(camPitch)
    local cp, sp = cos(p), sin(p)
    local fx, fy, fz = -sin(a) * cp, sp, -cos(a) * cp
    local rx, rz = cos(a), -sin(a)
    local ux, uy, uz = sin(a) * sp, cp, cos(a) * sp
    local ox, oy, oz = 0.2, -0.22, -0.62
    if w.id == "rpg" then ox, oy, oz = 0.26, -0.2, -0.75 end
    if w.id == "stinger" then ox, oy, oz = 0.27, -0.24, -0.85 end
    if PL.scoped then
      ox, oy, oz = 0, -0.17, -0.5
      if w.id == "glock" then oy = -0.09 elseif w.id == "rpg" then ox, oz = 0.14, -0.65 elseif w.id == "stinger" then ox, oy, oz = 0.18, -0.3, -0.8 end
      local s, at = MODS.sel[w.id], MODS.at[w.id]
      if s then oy = -((s.sight == 1) and at.iron or at.oy) end
    end
    local rec = PL.recoil or 0
    oz = oz + rec * 0.07
    if PL.reload > 0 then oy = oy - 0.16 end
    if PL.moving then
      ox = ox + sin((PL.bob or 0) * 0.5) * 0.008
      oy = oy + abs(sin((PL.bob or 0) * 0.5)) * 0.008
    end
    local k = 0.5
    local pos = { ex + k * (rx * ox + ux * oy - fx * oz), ey + k * (uy * oy - fy * oz), ez + k * (rz * ox + uz * oy - fz * oz) }
    local rot = { camPitch + rec * 2.5 - (PL.reload > 0 and 14 or 0), PL.yaw, 0 }
    for _, id in ipairs(shown) do
      SC.vis(id, true)
      SC.set(id, pos[1], pos[2], pos[3], rot[1], rot[2], rot[3], k, k, k)
    end
    MODS.place(w.id, pos, rot, k)
  end

  -- soldiers: walking legs, and a fall when killed
  for _, b in ipairs(BOTS) do
    local ob = b.ob
    local bid, lid, rid, gid = ob[1], ob[2], ob[3], ob[4]
    local a = rad(b.yaw)
    local fx, fz, rx, rz = -sin(a), -cos(a), cos(a), -sin(a)
    local by = b.y or 0
    if b.mount and b.mount.alive and b.mount.SEATS and b.mount.SEATS[b.seat or 1] then
      local tk, s = b.mount, b.mount.SEATS[b.seat or 1]
      local ta = rad(tk.yaw)
      local px, pz = tk.x - sin(ta) * s[1] + cos(ta) * s[2], tk.z - cos(ta) * s[1] - sin(ta) * s[2]
      local sy, syaw = s[3] + (tk.y or 0), tk.yaw
      if tk.ifv then
        sy = sy + s[1] * sin(rad(tk.pit or 0))
        syaw = tk.yaw + (s[2] < 0 and -90 or 90)
      end
      SC.vis(bid, true)
      if tk.ifv then
        SC.model(bid, "sit")
        SC.set(bid, px, sy, pz, 0, syaw, 0)
        SC.vis(lid, false)
        SC.vis(rid, false)
        SC.vis(gid, false)
      else
        -- deck rider: hips on the armour, knees up, rifle in both hands
        local cx, cz = cos(ta), -sin(ta)
        SC.model(bid, "body")
        SC.set(bid, px, sy - 0.75, pz, 0, tk.yaw, 0)
        SC.vis(lid, true)
        SC.model(lid, "leg_ride")
        SC.set(lid, px - cx * 0.14, sy + 0.18, pz - cz * 0.14, 0, tk.yaw, 0)
        SC.vis(rid, true)
        SC.model(rid, "leg_ride")
        SC.set(rid, px + cx * 0.14, sy + 0.18, pz + cz * 0.14, 0, tk.yaw, 0)
        SC.vis(gid, true)
        SC.model(gid, (b.team == "ru") and "ak74" or "m4")
        SC.set(gid, px - sin(ta) * 0.4 + cx * 0.1, sy + 0.525, pz - cos(ta) * 0.4 + cz * 0.1, 0, tk.yaw, 0)
      end
      b.vis = true
    elseif b.alive then
      local bob = abs(sin(b.step)) * 0.04
      local swing = b.moving and sin(b.step) * 32 or 0
      SC.vis(bid, true)
      SC.model(bid, "body")
      SC.set(bid, b.x, by + bob, b.z, 0, b.yaw, 0)
      -- the leg coming forward bends at the knee
      local fwd = cos(b.step)
      SC.model(lid, (b.moving and fwd > 0.25) and "leg_b" or "leg")
      SC.model(rid, (b.moving and fwd < -0.25) and "leg_b" or "leg")
      SC.vis(lid, true)
      SC.set(lid, b.x - rx * 0.12, by + 0.93, b.z - rz * 0.12, swing, b.yaw, 0)
      SC.vis(rid, true)
      SC.set(rid, b.x + rx * 0.12, by + 0.93, b.z + rz * 0.12, -swing, b.yaw, 0)
      SC.vis(gid, true)
      if b.aaT then
        SC.model(gid, "stinger")
        SC.set(gid, b.x + rx * 0.24 + fx * 0.15, by + 1.6 + bob, b.z + rz * 0.24 + fz * 0.15, b.aaPitch or 20, b.yaw, 0)
      elseif b.rpg and (b.rpgCd or 9) < 1.2 then
        SC.model(gid, "rpg")
        SC.set(gid, b.x + rx * 0.24 + fx * 0.1, by + 1.55 + bob, b.z + rz * 0.24 + fz * 0.1, 0, b.yaw, 0)
      else
        SC.model(gid, (b.team == "ru") and "ak74" or "m4")
        SC.set(gid, b.x + fx * 0.4 + rx * 0.1, by + 1.275 + bob, b.z + fz * 0.4 + rz * 0.1, 0, b.yaw, 0)
      end
      b.vis = true
    elseif b.fall and b.fall < (b.rag and 3.0 or 1.6) then
      SC.model(lid, "leg")
      SC.model(rid, "leg")
      if b.pbody then
        SC.vis(bid, true)
        SC.model(bid, "body")
        SC.vis(lid, false)
        SC.vis(rid, false)
        SC.vis(gid, false)
        b.vis = true
      else
        local t = min(1, b.fall / 0.35) * 88
        local lift = 0
        if b.rag then
          t = min(1, b.fall / 0.25) * 88 + (b.spin or 0) * min(b.fall, 0.6)
          lift = b.ragy or 0
        end
        local s, c = sin(rad(t)), cos(rad(t))
        local hx, hz = b.x - fx * 0.93 * s, b.z - fz * 0.93 * s
        SC.vis(bid, true)
        SC.model(bid, "body")
        SC.set(bid, b.x, by + max(0.05, 0.18 * s + lift), b.z, t, b.yaw, 0)
        SC.vis(lid, true)
        SC.set(lid, hx - rx * 0.12, by + max(0.05, 0.93 * c + 0.18 * s + lift), hz - rz * 0.12, t, b.yaw, 0)
        SC.vis(rid, true)
        SC.set(rid, hx + rx * 0.12, by + max(0.05, 0.93 * c + 0.18 * s + lift), hz + rz * 0.12, t, b.yaw, 0)
        SC.vis(gid, false)
        b.vis = true
      end
    else
      SC.vis(bid, false)
      SC.vis(lid, false)
      SC.vis(rid, false)
      SC.vis(gid, false)
      b.vis = false
    end
  end

  -- Leopard 2A8 (US) and T-90M (RU) with suspension: the hull pitches under
  -- acceleration, rolls in turns, bobs on its springs, kicks up dust when moving
  for _, tk in ipairs(TANKS) do
    if tk.alive then
      local dtm = max(dt, 0.001)
      local vx, vz = (tk.x - (tk.spx or tk.x)) / dtm, (tk.z - (tk.spz or tk.z)) / dtm
      tk.spx, tk.spz = tk.x, tk.z
      local a = rad(tk.yaw)
      local sv = -sin(a) * vx - cos(a) * vz
      local acc = clamp((sv - (tk.sps or 0)) / dtm, -14, 14)
      tk.sps = sv
      local tp = clamp(acc * 0.4, -4, 4)
      tk.susP = (tk.susP or 0) + (tp - (tk.susP or 0)) * clamp(dtm * 5, 0, 1)
      local yr = angdiff(tk.yaw, tk.spyaw or tk.yaw) / dtm
      tk.spyaw = tk.yaw
      local sp = min(sqrt(vx * vx + vz * vz), 7)
      local trr = clamp(-yr * 0.15, -5, 5)
      tk.susR = (tk.susR or 0) + (trr - (tk.susR or 0)) * clamp(dtm * 4, 0, 1)
      tk.susB = sin((S.time or 0) * 9) * sp * 0.006
      if sp > 1.5 and random() < dt * 6 then smoke(tk.x + sin(a) * 3.6, 0.3, tk.z + cos(a) * 3.6) end
    end
  end
  for i, tk in ipairs(TANKS) do
    local n = SC.kn[i]
    local sp2, sr2 = 0, 0
    if TERR.on then
      local ta = rad(tk.yaw)
      local tfx, tfz, trx, trz = -sin(ta), -cos(ta), cos(ta), -sin(ta)
      local hf, hb2 = groundY(tk.x + tfx * 2.6, tk.z + tfz * 2.6), groundY(tk.x - tfx * 2.6, tk.z - tfz * 2.6)
      local hr, hl = groundY(tk.x + trx * 1.9, tk.z + trz * 1.9), groundY(tk.x - trx * 1.9, tk.z - trz * 1.9)
      sp2 = clamp(deg(atan(hf - hb2, 5.2)), -18, 18)
      sr2 = clamp(deg(atan(hr - hl, 3.8)), -18, 18)
    end
    SC.vis(n .. "_hull", tk.alive)
    SC.vis(n .. "_turret", tk.alive)
    SC.set(n .. "_hull", tk.x, (tk.y or 0) + (tk.susB or 0), tk.z, (tk.susP or 0) + sp2, tk.yaw, (tk.susR or 0) + sr2)
    SC.set(n .. "_turret", tk.x, (tk.y or 0) + (tk.susB or 0), tk.z, (tk.susP or 0) + sp2, tk.tur, (tk.susR or 0) + sr2)
    tk.pit = (tk.susP or 0) + sp2
    tk.rol = (tk.susR or 0) + sr2
    if BANANA.LIST[tk] then
      local okB, errB = pcall(BANANA.push, tk, n)
      if not okB and not BANANA.warned then BANANA.warned = true; kb.log("block_front: bananaking " .. tostring(errB)) end
    end
    if tk.ifv then
      -- ramp: down when parked for 1 s or when someone gets in or out, up when driving
      tk.stillT = abs(tk.sps or 0) < 0.6 and (tk.stillT or 0) + dt or 0
      tk.doorT = max(0, (tk.doorT or 0) - dt)
      local want = (tk.doorT > 0 or tk.stillT > 1.0) and 1 or 0
      tk.door = (tk.door or 0) + clamp(want - (tk.door or 0), -dt * 1.2, dt * 1.2)
      local a, p = rad(tk.yaw), rad(tk.pit)
      local back = 3.45 * cos(p) + 0.55 * sin(p)
      SC.vis("tank4_ramp", tk.alive)
      SC.set("tank4_ramp", tk.x + sin(a) * back, (tk.y or 0) + (tk.susB or 0) + 0.55 * cos(p) - 3.45 * sin(p),
             tk.z + cos(a) * back, tk.pit + tk.door * 112, tk.yaw, (tk.susR or 0) + sr2)
    end
  end

  -- far scenery in and out (streaming), then broken walls, roofs, rubble
  streamStep(dt)

  -- flying debris and smoke
  for i, d in ipairs(DEBP) do
    local id = "deb" .. i
    if d.life > 0 then
      SC.vis(id, true)
      SC.set(id, d.x, d.y, d.z, d.life * 300, d.life * 210, 0, d.size, d.size, d.size)
      if d.dirty then SC.mat(id, d.color, false); d.dirty = false end
    else
      SC.vis(id, false)
    end
  end
  for i, s in ipairs(SMKP) do
    local id = "smk" .. i
    if s.life > 0 then
      local size = 0.6 + (1.6 - s.life) * 0.9
      SC.vis(id, true)
      SC.set(id, s.x, s.y, s.z, nil, nil, nil, size, size, size)
    else
      SC.vis(id, false)
    end
  end

  HELI.push(dt, ex, ey, ez)
  KA.push(dt, ex, ey, ez)
  AA.push(dt, ex, ey, ez)

  -- rockets in flight
  for i = 1, 8 do
    local id, fid, r = "rk" .. i, "rkf" .. i, RK[i]
    if r then
      local pit, yw = deg(atan(r.vy, sqrt(r.vx * r.vx + r.vz * r.vz))), deg(atan(-r.vx, -r.vz))
      SC.vis(id, true)
      if r.heli then
        SC.set(id, r.x, r.y, r.z, pit - 90, yw, 0, 0.18, 1.3, 0.18)   -- slim, lying along its path
        local back = 0.85 / max(1, sqrt(r.vx * r.vx + r.vy * r.vy + r.vz * r.vz))
        local s = 0.4 + random() * 0.25                              -- flickering flame
        SC.vis(fid, true)
        SC.set(fid, r.x - r.vx * back, r.y - r.vy * back, r.z - r.vz * back, 0, 0, 0, s, s, s)
      else
        SC.set(id, r.x, r.y, r.z, pit, yw, 0, 1, 1, 1)
        SC.vis(fid, false)
      end
    else
      SC.vis(id, false)
      SC.vis(fid, false)
    end
  end

  -- fx pool
  for i, f in ipairs(FXP) do
    local id = "fx" .. i
    if f.life > 0 then
      SC.vis(id, true)
      SC.set(id, f.x, f.y, f.z, nil, nil, nil, f.size, f.size, f.size)
      SC.mat(id, f.color, true)
    else
      SC.vis(id, false)
    end
  end

  -- grenades
  for i = 1, 3 do
    local id, g = "gr" .. i, GR[i]
    if g then
      SC.vis(id, true)
      SC.set(id, g.x, g.y, g.z)
    else
      SC.vis(id, false)
    end
  end

  -- explosion
  if S.boom then
    local s = (1 + S.boom.t * 22) * (S.boom.big or 1)
    SC.vis("boom", true)
    SC.set("boom", S.boom.x, S.boom.y, S.boom.z, nil, nil, nil, s, s, s)
  else
    SC.vis("boom", false)
  end

  -- objectives
  for _, f in ipairs(FLAGS) do
    local zc = (f.owner == "us") and "#4aa8ff" or ((f.owner == "ru") and "#ff4a3a" or "#e8e8e8")
    if f.capTeam and f.cap > 0 then zc = "#ffd84a" end
    local dx, dz = cw(f.cx), cw(f.cz)
    local gy = groundY(dx, dz)
    SC.set("flag" .. f.id .. "_disc", dx, gy + 0.06, dz)
    SC.set("flag" .. f.id .. "_beam", dx, gy + 8, dz)
    SC.mat("flag" .. f.id .. "_disc", zc, true)
    SC.mat("flag" .. f.id .. "_beam", zc, true)
  end

  TSND.update(ex, ey, ez, PL.yaw)

  local send = {}
  for id in pairs(SC.send) do send[id] = SC.cache[id]; SC.send[id] = nil end
  for oid, p in pairs(PEND) do send[oid] = p end
  PEND = {}
  local camChanged = not (SC.same(SC.cam.x or 1e9, ex) and SC.same(SC.cam.y or 1e9, ey) and SC.same(SC.cam.z or 1e9, ez)
    and SC.same(SC.cam.yaw or 1e9, PL.yaw) and SC.same(SC.cam.pitch or 1e9, camPitch) and SC.same(SC.cam.fov or 1e9, PL.fov))
  if camChanged then
    SC.cam.x, SC.cam.y, SC.cam.z = ex, ey, ez
    SC.cam.yaw, SC.cam.pitch, SC.cam.fov = PL.yaw, camPitch, PL.fov
  end
  if next(send) or camChanged then
    local patch = { objects = send }
    if camChanged then
      patch.camera = { pos = { ex, ey, ez }, yaw = PL.yaw, pitch = camPitch, fov = PL.fov }
    end
    kb.scene("world", patch)
  end

  local scoped = PL.scoped and PL.alive and weapon().id == "sniper"
  local uHurt, uScope, uNV = clamp(S.hurt, 0, 1), scoped and 1 or 0, S.nv and 1 or 0
  local uFlash, uDark = clamp(S.flash, 0, 1), (PL.alive or DEPLOY.on) and 0 or 0.6
  local nvOn = uNV > 0.5
  if nvOn then SC.nvT = ((SC.nvT or 0) + dt) % 1000 end   -- night-vision grain time: pushed only while NV is on, so the fx layer is not redrawn every frame
  if nvOn or not (SC.same(SC.uni.uHurt or 1e9, uHurt) and SC.same(SC.uni.uScope or 1e9, uScope) and SC.same(SC.uni.uNV or 1e9, uNV)
    and SC.same(SC.uni.uFlash or 1e9, uFlash) and SC.same(SC.uni.uDark or 1e9, uDark)) then
    SC.uni.uHurt, SC.uni.uScope, SC.uni.uNV = uHurt, uScope, uNV
    SC.uni.uFlash, SC.uni.uDark = uFlash, uDark
    SC.uni.uT = SC.nvT or 0
    kb.glUniforms("fx", SC.uni)
  end
end

-- ---------- HUD ----------
local BTN = {}
local function layout()
  local ok, s = pcall(kb.keyboardSize)
  if ok and s and s.width and s.width > 100 then W, H = s.width, s.height end
  BTN = {
    fire   = { W - 92,  H - 92,  46 },
    aim    = { W - 182, H - 64,  27 },
    reload = { W - 60,  H - 190, 25 },
    gren   = { W - 142, H - 152, 25 },
    swap   = { W - 224, H - 122, 25 },
    nv     = { W - 52,  H - 266, 19 },
    res    = { W - 100, H - 266, 19 },
    strm   = { W - 148, H - 266, 19 },
    mods   = { W - 196, H - 266, 19 },
    arty   = { W - 244, H - 266, 19 },
    drive  = { W - 250, H - 200, 30 },
    ride   = { W - 318, H - 200, 24 },
  }
end

local function fmtTime(t)
  t = max(0, floor(t))
  return string.format("%02d:%02d", floor(t / 60), t % 60)
end

local function bearing() return (-PL.yaw) % 360 end

local function hudTop()
  local it = {}
  local function add(o) it[#it + 1] = o end
  local cx = W / 2
  add({ type = "rect", x = cx - 150, y = 6, w = 300, h = 24, color = "#000000", alpha = 0.38, radius = 6 })
  add({ type = "text", x = cx - 105, y = 10, text = "US  " .. S.score.us, size = 13, bold = true, center = true, color = "#6fb3ff" })
  add({ type = "text", x = cx, y = 10, text = fmtTime(S.time), size = 13, bold = true, center = true, color = "#ffffff" })
  add({ type = "text", x = cx + 105, y = 10, text = S.score.ru .. "  RU", size = 13, bold = true, center = true, color = "#ff7a6a" })
  add({ type = "rect", x = cx - 150, y = 32, w = 145 * clamp(S.score.us / GOAL, 0, 1), h = 3, color = "#4aa8ff", alpha = 0.95 })
  local rw = 145 * clamp(S.score.ru / GOAL, 0, 1)
  add({ type = "rect", x = cx + 150 - rw, y = 32, w = rw, h = 3, color = "#ff4a3a", alpha = 0.95 })
  local nd = 1e18
  for i, f in ipairs(FLAGS) do
    local col = (f.owner == "us") and "#4aa8ff" or ((f.owner == "ru") and "#ff4a3a" or "#e8e8e8")
    if f.capTeam and f.cap > 0 then col = "#ffd84a" end
    local bx = cx - 116 + (i - 1) * 64
    add({ type = "rect", x = bx, y = 40, w = 40, h = 18, color = "#000000", alpha = 0.4, radius = 4 })
    add({ type = "text", x = bx + 20, y = 43, text = f.id, size = 12, bold = true, center = true, color = col })
    if f.capTeam and f.cap > 0 then
      add({ type = "rect", x = bx, y = 59, w = 40 * clamp(f.cap / 100, 0, 1), h = 2,
            color = (f.capTeam == "us") and "#4aa8ff" or "#ff4a3a", alpha = 0.95 })
    end
    local dx, dz = cw(f.cx) - PL.x, cw(f.cz) - PL.z
    nd = min(nd, dx * dx + dz * dz)
  end
  local dist = floor(sqrt(nd) / 5 + 0.5) * 5
  add({ type = "text", x = cx, y = 63, text = dist .. " m to nearest flag", size = 10, bold = true, center = true, color = "#ffffff", alpha = 0.85 })
  if S.banner then
    add({ type = "text", x = cx, y = 78, text = S.banner.text, size = 17, bold = true, center = true, color = S.banner.color })
  end
  for i, f in ipairs(S.feed) do
    add({ type = "text", x = 14, y = 36 + (i - 1) * 14, text = f.text, size = 11, color = f.color, alpha = clamp(3.5 - f.t * 0.6, 0.2, 1) })
  end
  return it
end

local function hudCmp()
  local it = {}
  local cx = W / 2
  local y = 56
  it[#it + 1] = { type = "rect", x = cx - 90, y = y + 15, w = 180, h = 1, color = "#ffffff", alpha = 0.3 }
  local hd = bearing()
  local marks = { { 0, "N" }, { 45, "NE" }, { 90, "E" }, { 135, "SE" }, { 180, "S" }, { 225, "SW" }, { 270, "W" }, { 315, "NW" } }
  for _, m in ipairs(marks) do
    local off = angdiff(m[1], hd)
    if abs(off) < 58 then
      it[#it + 1] = { type = "text", x = cx + off * 1.5, y = y, text = m[2], size = 10, bold = true, center = true, color = "#ffffff", alpha = 0.8 }
    end
  end
  -- nearest objective direction
  local nf = flagNear(PL.x, PL.z)
  local zx, zz = cw(nf.cx), cw(nf.cz)
  local want = (-deg(atan(-(zx - PL.x), -(zz - PL.z)))) % 360
  local zo = clamp(angdiff(want, hd), -58, 58)
  local zc = (nf.owner == "us") and "#4aa8ff" or ((nf.owner == "ru") and "#ff4a3a" or "#ffd84a")
  it[#it + 1] = { type = "text", x = cx + zo * 1.5, y = y + 16, text = nf.id, size = 10, bold = true, center = true, color = zc }
  it[#it + 1] = { type = "text", x = cx, y = y - 12, text = string.format("%03d", floor(hd)), size = 10, center = true, color = "#ffffff", alpha = 0.7 }
  return it
end

local function hudBot()
  local it = {}
  local function add(o) it[#it + 1] = o end
  local w = weapon()
  local cx = W / 2
  if PL.fly then
    add({ type = "text", x = cx, y = H - 56, text = "APACHE  " .. max(0, math.ceil(HELI.left)) .. "s", size = 20, bold = true, center = true, color = "#8fe0ff" })
    add({ type = "text", x = cx, y = H - 30, text = (HELI.rocketCd > 0) and "ROCKETS RELOADING" or "ROCKETS READY", size = 11, center = true, color = "#ffffff" })
    return it
  end
  if PL.alive then
    add({ type = "text", x = cx, y = H - 64, text = w.mode .. " " .. w.name, size = 11, center = true, color = "#ffffff", alpha = 0.85 })
    local ammo = PL.ammo[PL.wi]
    local label = (PL.reload > 0) and "RELOADING" or (ammo .. " / " .. PL.res[PL.wi])
    local col = (ammo <= 0 or PL.reload > 0) and "#ff7a6a" or "#ffffff"
    add({ type = "text", x = cx, y = H - 50, text = label, size = 20, bold = true, center = true, color = col })
    add({ type = "text", x = cx + 108, y = H - 46, text = "GRENADE x" .. PL.gren, size = 11, bold = true, center = true, color = "#ffe9b0" })
  end
  local hpMax = (TANK.driven and TANK.MAXHP) or (TANK4.driven and TANK4.MAXHP) or 100
  local hp = clamp(PL.hp, 0, hpMax)
  add({ type = "rect", x = cx - 70, y = H - 20, w = 140, h = 8, color = "#000000", alpha = 0.45, radius = 4 })
  local hc = (hp > hpMax * 0.55) and "#5be07a" or ((hp > hpMax * 0.25) and "#ffc94a" or "#ff4a3a")
  add({ type = "rect", x = cx - 70, y = H - 20, w = 140 * hp / hpMax, h = 8, color = hc, alpha = 0.95, radius = 4 })
  return it
end

local function hudFx()
  local it = {}
  local function add(o) it[#it + 1] = o end
  local cx, cy = W / 2, H / 2
  local w = weapon()
  if S.over then
    add({ type = "rect", x = 0, y = 0, w = W, h = H, color = "#000000", alpha = 0.6 })
    local title = (S.over == "win") and "VICTORY" or ((S.over == "lose") and "DEFEAT" or "DRAW")
    local tc = (S.over == "win") and "#8fe0ff" or ((S.over == "lose") and "#ff7a6a" or "#ffd84a")
    add({ type = "text", x = cx, y = H * 0.18, text = title, size = 30, bold = true, center = true, color = tc })
    add({ type = "text", x = cx, y = H * 0.18 + 44, text = "US " .. S.score.us .. "   -   " .. S.score.ru .. " RU", size = 16, bold = true, center = true, color = "#ffffff" })
    add({ type = "text", x = cx, y = H * 0.18 + 70, text = "Kills " .. S.kills .. "    Deaths " .. S.deaths, size = 13, center = true, color = "#e6e6e6" })
    local c = BTN.restart
    add({ type = "circle", x = c[1] - c[3], y = c[2] - c[3], r = c[3], color = "#2b3138", alpha = 0.95 })
    add({ type = "circle", x = c[1] - c[3], y = c[2] - c[3], r = c[3], color = "#ffffff", stroke = 2, alpha = 0.8 })
    add({ type = "text", x = c[1], y = c[2] - 8, text = "AGAIN", size = 13, bold = true, center = true, color = "#ffffff" })
    return it
  end
  if not PL.alive then
    add({ type = "text", x = cx, y = cy - 40, text = "YOU WERE KILLED", size = 22, bold = true, center = true, color = "#ff5a4a" })
    add({ type = "text", x = cx, y = cy - 10, text = "by " .. tostring(PL.killer), size = 13, center = true, color = "#ffffff" })
    add({ type = "text", x = cx, y = cy + 14, text = "Respawn in " .. max(1, math.ceil(PL.deadT)), size = 13, center = true, color = "#ffd84a" })
    if S.heliReady then
      add({ type = "text", x = cx, y = cy + 34, text = "10 KILL STREAK", size = 12, bold = true, center = true, color = "#8fe0ff" })
      for _, v in ipairs({ { BTN.heli, "APACHE", "#2f8bff" }, { BTN.skip, "SKIP", "#2b3138" } }) do
        local c = v[1]
        add({ type = "circle", x = c[1] - c[3], y = c[2] - c[3], r = c[3], color = v[3], alpha = 0.9 })
        add({ type = "circle", x = c[1] - c[3], y = c[2] - c[3], r = c[3], color = "#ffffff", stroke = 2, alpha = 0.8 })
        add({ type = "text", x = c[1], y = c[2] - 7, text = v[2], size = 12, bold = true, center = true, color = "#ffffff" })
      end
    end
  else
    local scopedSn = PL.scoped and w.id == "sniper"
    if PL.fly then
      add({ type = "circle", x = cx - 14, y = cy - 14, r = 14, color = "#8fe0ff", stroke = 2, alpha = 0.85 })
      add({ type = "rect", x = cx - 1, y = cy - 1, w = 3, h = 3, color = "#ffffff" })
    elseif not scopedSn then
      local g = 5 + ((PL.moving and 5 or 0) + (PL.recoil or 0) * 7) * ((w.id == "sniper") and 2 or 1)
      g = floor(g)
      add({ type = "rect", x = cx - g - 7, y = cy - 1, w = 7, h = 2, color = "#ffffff", alpha = 0.8 })
      add({ type = "rect", x = cx + g,     y = cy - 1, w = 7, h = 2, color = "#ffffff", alpha = 0.8 })
      add({ type = "rect", x = cx - 1, y = cy - g - 7, w = 2, h = 7, color = "#ffffff", alpha = 0.8 })
      add({ type = "rect", x = cx - 1, y = cy + g,     w = 2, h = 7, color = "#ffffff", alpha = 0.8 })
    end
    if (PL.hitMark or 0) > 0 then
      add({ type = "text", x = cx, y = cy - 11, text = "X", size = 20, bold = true, center = true, color = PL.hitMarkKill and "#ff3a2a" or "#ffffff" })
    end
    if (PL.prot or 0) > 0 then
      add({ type = "text", x = cx, y = cy + 60, text = "SPAWN PROTECTION", size = 10, center = true, color = "#8fe0ff", alpha = 0.8 })
    end
  end
  for i, p in ipairs(S.pops) do
    add({ type = "text", x = cx + 50, y = cy - 6 - p.t * 28, text = p.text, size = 15, bold = true, color = p.color, alpha = clamp(1.6 - p.t, 0, 1) })
  end
  if (S.hitDirT or 0) > 0 and PL.alive then
    local d = S.hitDir or 0
    local gx, gy, glyph = cx, 100, "^"
    if d > 35 and d < 145 then gx, gy, glyph = 44, cy, "<"
    elseif d < -35 and d > -145 then gx, gy, glyph = W - 44, cy, ">"
    elseif abs(d) >= 145 then gx, gy, glyph = cx, H - 90, "v" end
    add({ type = "text", x = gx, y = gy - 12, text = glyph, size = 26, bold = true, center = true, color = S.hitDirCol or "#ff3a2a", alpha = clamp(S.hitDirT, 0, 1) })
  end
  if S.intro > 0 then
    add({ type = "text", x = cx, y = H * 0.3, text = "BLOCK FRONT", size = 26, bold = true, center = true, color = "#ffffff", alpha = clamp(S.intro, 0, 1) })
    add({ type = "text", x = cx, y = H * 0.3 + 36, text = "Capture A B C D. First to " .. GOAL .. " wins.", size = 13, center = true, color = "#ffd84a", alpha = clamp(S.intro, 0, 1) })
  end
  return it
end

local function hudBtn()
  local it = {}
  local function circ(c, label, size, on)
    it[#it + 1] = { type = "circle", x = c[1] - c[3], y = c[2] - c[3], r = c[3], color = on and "#ffe9b0" or "#ffffff", alpha = on and 0.4 or 0.14 }
    it[#it + 1] = { type = "circle", x = c[1] - c[3], y = c[2] - c[3], r = c[3], color = "#ffffff", stroke = 2, alpha = 0.45 }
    it[#it + 1] = { type = "text", x = c[1], y = c[2] - size / 2 - 1, text = label, size = size, bold = true, center = true, color = "#ffffff", alpha = 0.9 }
  end
  if PL.fly then
    circ(BTN.fire, "GUN", 13, U.fire ~= nil)
    circ(BTN.gren, "RKT", 9, HELI.rocketCd > 0)
    circ(BTN.drive, "EXIT", 10, false)
    circ(BTN.nv, "NV", 9, S.nv)
    circ(BTN.reload, "FLR " .. (HELI.flares or 0), 9, (HELI.flareCd or 0) > 0)
    return it
  end
  circ(BTN.fire, "FIRE", 13, U.fire ~= nil)
  circ(BTN.aim, "AIM", 10, PL.scoped)
  circ(BTN.reload, "RLD", 9, PL.reload > 0)
  circ(BTN.gren, (TANK.driven or TANK4.driven) and "MG" or "NADE", 9, U.mg ~= nil)
  circ(BTN.swap, "SWAP", 9, false)
  circ(BTN.mods, "MODS", 9, MODS.open)
  MODS.draw(it)
  circ(BTN.nv, "NV", 9, S.nv)
  local left = math.ceil(ARTY.plAt - ARTY.t)
  circ(BTN.arty, left > 0 and tostring(left) or "ARTY", 9, ARTY.ready())
  local dv = drivableTank()
  if dv then circ(BTN.drive, dv.driven and "EXIT" or "ENTER", 10, dv.driven == true) end
  if PL.mount then circ(BTN.ride, "DROP", 9, true)
  elseif dv and dv.driven and dv.pax and #dv.pax > 0 then circ(BTN.ride, "DROP", 9, true)
  elseif not dv and rideTarget() then circ(BTN.ride, "RIDE", 9, false) end
  -- view switches: small title on top, current value below
  for _, v in ipairs({ { BTN.res, "RES", VW.resText(), VW.resLock }, { BTN.strm, "MAP", VW.streamText(), VW.streamR > 0 } }) do
    local c = v[1]
    it[#it + 1] = { type = "circle", x = c[1] - c[3], y = c[2] - c[3], r = c[3], color = v[4] and "#ffe9b0" or "#ffffff", alpha = v[4] and 0.4 or 0.14 }
    it[#it + 1] = { type = "circle", x = c[1] - c[3], y = c[2] - c[3], r = c[3], color = "#ffffff", stroke = 2, alpha = 0.45 }
    it[#it + 1] = { type = "text", x = c[1], y = c[2] - 13, text = v[2], size = 8, bold = true, center = true, color = "#ffffff", alpha = 0.75 }
    it[#it + 1] = { type = "text", x = c[1], y = c[2] - 2, text = v[3], size = 10, bold = true, center = true, color = "#ffffff", alpha = 0.95 }
  end
  return it
end

local function joy()
  local it = {}
  local function circle(cx, cy, r, color, stroke, alpha)
    it[#it + 1] = { type = "circle", x = cx - r, y = cy - r, r = r, color = color, stroke = stroke, alpha = alpha }
  end
  if S.over then return { { type = "circle", x = -10, y = -10, r = 1, color = "#000000", alpha = 0 } } end
  if U.move then
    circle(U.ox, U.oy, 54, "#ffffff", 2, 0.30)
    circle(U.ox + U.sx * 54, U.oy + U.sy * 54, 22, "#ffffff", 0, 0.35)
  else
    circle(105, H - 88, 54, "#ffffff", 2, 0.12)
  end
  return it
end

local hudKeys = {}
local function defineIf(name, key, builder, force)
  if force or hudKeys[name] ~= key then
    hudKeys[name] = key
    kb.defineGroup(name, builder())
  end
end

local function refreshHud(force)
  if DEPLOY.on and not S.over then
    local blank = function() return { { type = "circle", x = -10, y = -10, r = 1, color = "#000000", alpha = 0 } } end
    for _, n in ipairs({ "hud_top", "hud_cmp", "hud_bot", "hud_btn", "hud_aa", "joy" }) do defineIf(n, "deploy", blank, force) end
    defineIf("hud_fx", table.concat({ "deploy", DEPLOY.sel, DEPLOY.cls, DEPLOY.prim[DEPLOY.cls], floor(DEPLOY.clock * 3),
      MODS.open and 1 or 0, MODS.key(), W, H }, "~"), DEPLOY.draw, force)
    return
  end
  local feedKey = ""
  for _, f in ipairs(S.feed) do feedKey = feedKey .. f.text .. floor(f.t * 2) end
  local nf = flagNear(PL.x, PL.z)
  local zd = floor(sqrt((cw(nf.cx) - PL.x) ^ 2 + (cw(nf.cz) - PL.z) ^ 2) / 5 + 0.5)
  defineIf("hud_top", table.concat({ S.score.us, S.score.ru, floor(S.time), flagsKey(), S.banner and S.banner.text or "", feedKey,
    zd, W }, "~"), hudTop, force)
  defineIf("hud_cmp", floor(bearing() / 2) .. "~" .. nf.id .. (nf.owner or "-") .. "~" .. floor(PL.x) .. "~" .. floor(PL.z) .. "~" .. W, hudCmp, force)
  local w = weapon()
  local hk = PL.fly and (math.ceil(HELI.left) .. (HELI.rocketCd > 0 and "c" or "r")) or (S.heliReady and "h" or "-")
  defineIf("hud_bot", table.concat({ hk, PL.wi, PL.ammo[PL.wi], PL.res[PL.wi], PL.reload > 0 and 1 or 0, floor(PL.hp / 4), PL.gren,
    PL.alive and 1 or 0, W, H }, "~"), hudBot, force)
  defineIf("hud_aa", AA.hudKey(weapon()), function() return AA.hud(W, H, weapon()) end, force)
  local popKey = ""
  for _, p in ipairs(S.pops) do popKey = popKey .. p.text .. floor(p.t * 12) end
  defineIf("hud_fx", table.concat({ hk, S.over or "-", PL.alive and 1 or 0, PL.alive and 0 or math.ceil(PL.deadT), PL.scoped and 1 or 0,
    w.id, floor((PL.recoil or 0) * 4), PL.moving and 1 or 0, (PL.hitMark or 0) > 0 and 1 or 0, PL.hitMarkKill and 1 or 0,
    (PL.prot or 0) > 0 and 1 or 0, popKey, (S.hitDirT or 0) > 0 and (floor((S.hitDir or 0) / 20) .. (S.hitDirCol or "")) or "n", floor(S.intro * 6), W, H }, "~"), hudFx, force)
  defineIf("hud_btn", table.concat({ hk, (U.fire and 1 or 0) + (U.mg and 2 or 0), PL.scoped and 1 or 0, PL.reload > 0 and 1 or 0, S.nv and 1 or 0,
    math.max(0, math.ceil(ARTY.plAt - ARTY.t)), ARTY.ready() and 1 or 0,
    VW.resText(), VW.streamText(), MODS.key(), drivableTank() and (drivableTank().driven and 2 or 1) or 0, PL.mount and 1 or 0,
    rideTarget() and 1 or 0, HELI.flares or 0, W, H }, "~"), hudBtn, force)
  local jk
  if S.over then jk = "over" elseif U.move then jk = floor(U.ox) .. "," .. floor(U.oy) .. "," .. floor(U.sx * 24) .. "," .. floor(U.sy * 24) else jk = "idle" end
  defineIf("joy", jk, joy, force)
end

-- ---------- touch ----------
local function hit(c, x, y, pad)
  local dx, dy = x - c[1], y - c[2]
  local r = c[3] + (pad or 8)
  return dx * dx + dy * dy <= r * r
end

local function onTouch(t)
  if not S.running then return end
  local id, x, y = t.pointer, t.x, t.y
  if t.type == "down" then
    if S.over then
      if hit(BTN.restart, x, y, 14) and S.overT > 1.0 then S.restart = true end
      return
    end
    if DEPLOY.on then DEPLOY.touch(x, y); return end
    if not PL.alive and S.heliReady then
      if hit(BTN.heli, x, y, 10) then HELI.deploy(); return end
      if hit(BTN.skip, x, y, 10) then PL.deadT = 0; return end
    end
    if PL.fly then
      if hit(BTN.drive, x, y) then HELI.endFlight()
      elseif hit(BTN.gren, x, y, 12) then HELI.playerRockets()
      elseif hit(BTN.reload, x, y, 8) then AA.playerFlare()
      elseif hit(BTN.nv, x, y, 6) then S.nv = not S.nv; kb.scene("world", { ambient = ambientColor() })
      elseif hit(BTN.fire, x, y, 14) then U.fire, U.fx, U.fy = id, x, y
      elseif x < W * 0.42 and not U.move then U.move, U.ox, U.oy, U.sx, U.sy = id, x, y, 0, 0
      elseif not U.look then U.look, U.lx, U.ly = id, x, y end
      return
    end
    local dv = drivableTank()
    if dv and hit(BTN.drive, x, y) then
      dv:toggle()
    elseif hit(BTN.ride, x, y, 6) then
      if PL.mount then
        dismountTank(PL)
        tone(300, 40, 0.1, "square")
      else
        local dtk = (TANK.driven and TANK) or (TANK4.driven and TANK4 or nil)
        if dtk then
          if dtk.pax and #dtk.pax > 0 then dropAll(dtk); feed("PASSENGERS DROPPED", "#ffd84a") end
        else
          local rt = rideTarget()
          if rt then
            mountTank(PL, rt)
            feed("RIDING " .. rt.name, "#ffd84a")
            tone(420, 40, 0.08, "square")
          end
        end
      end
    elseif dv and dv.driven and hit(BTN.gren, x, y) then U.mg = id
    elseif dv and dv.driven and (hit(BTN.aim, x, y) or hit(BTN.reload, x, y) or hit(BTN.gren, x, y) or hit(BTN.swap, x, y)) then
      -- hand weapons are off while inside the tank
    elseif hit(BTN.aim, x, y) then
      if PL.alive and PL.reload <= 0 then PL.scoped = not PL.scoped end
    elseif MODS.tap(x, y) then
    elseif hit(BTN.mods, x, y, 6) then MODS.open = (not MODS.open) and MODS.gun() ~= nil; tone(900, 25, 0.06, "square")
    elseif hit(BTN.reload, x, y) then startReload()
    elseif hit(BTN.gren, x, y) then throwGrenade()
    elseif hit(BTN.swap, x, y) then switchWeapon()
    elseif hit(BTN.arty, x, y, 6) then ARTY.playerCall()
    elseif hit(BTN.nv, x, y, 6) then S.nv = not S.nv; kb.scene("world", { ambient = ambientColor() }); tone(900, 25, 0.06, "square")
    elseif hit(BTN.res, x, y, 6) then VW.cycleRes(); tone(900, 25, 0.06, "square")
    elseif hit(BTN.strm, x, y, 6) then VW.cycleStream(); tone(900, 25, 0.06, "square")
    elseif hit(BTN.fire, x, y, 14) then
      U.fire, U.fx, U.fy = id, x, y
      PL.firePress = true
    elseif x < W * 0.42 and not U.move then
      U.move, U.ox, U.oy, U.sx, U.sy = id, x, y, 0, 0
    elseif not U.look then
      U.look, U.lx, U.ly = id, x, y
    end
  elseif t.type == "move" then
    local sens = LOOK_SENS * (PL.scoped and (weapon().id == "sniper" and 0.3 or 0.6) or 1)
    if id == U.move then
      local dx, dy = (x - U.ox) / 54, (y - U.oy) / 54
      local m = sqrt(dx * dx + dy * dy)
      if m > 1 then dx, dy = dx / m, dy / m end
      U.sx, U.sy = dx, dy
    elseif id == U.look then
      PL.yaw = (PL.yaw - (x - U.lx) * sens) % 360
      PL.pitch = clamp(PL.pitch - (y - U.ly) * sens, -75, 75)
      U.lx, U.ly = x, y
    elseif id == U.fire then
      PL.yaw = (PL.yaw - (x - U.fx) * sens) % 360
      PL.pitch = clamp(PL.pitch - (y - U.fy) * sens, -75, 75)
      U.fx, U.fy = x, y
    end
  else
    if id == U.move then U.move, U.sx, U.sy = nil, 0, 0 end
    if id == U.look then U.look = nil end
    if id == U.fire then U.fire = nil end
    if id == U.mg then U.mg = nil end
    if t.type == "cancel" and id == nil then U.move, U.look, U.fire, U.mg = nil, nil, nil, nil; U.sx, U.sy = 0, 0 end
  end
end

-- ---------- game flow ----------
-- 20 s warm-up: invisible box around each base (x0, x1, z0, z1)
PREP = { T = 20, us = { 2, 60, 150, 280 }, ru = { 440, 498, 150, 280 } }
function PREP.hold(e)
  local b = PREP[e.team]
  if b then e.x, e.z = clamp(e.x, b[1], b[2]), clamp(e.z, b[3], b[4]) end
end
function PREP.tick(dt)
  S.prep = max(0, S.prep - dt)
  if S.prep <= 0 then banner("GO! GO! GO!", "#ffd84a", 2.5); return end
  local n = math.ceil(S.prep)
  if n ~= S.prepShown then S.prepShown = n; banner("PREPARE " .. n, "#ffd84a", 1.2) end
  PREP.hold(PL)
  for _, b in ipairs(BOTS) do PREP.hold(b) end
  for _, tk in ipairs(TANKS) do
    if rawget(tk, "driven") then PREP.hold(tk) end
  end
end

-- ---------- gun attachments ----------
MODS = { open = false,
  rows = { { k = "sight", n = "SIGHT", list = { "IRON", "RED DOT", "4X SCOPE" } },
           { k = "muzzle", n = "MUZZLE", list = { "STOCK", "SUPPRESSOR" } },
           { k = "grip", n = "GRIP", list = { "NONE", "FOREGRIP" } },
           { k = "mag", n = "MAG", list = { "30 RND", "45 RND" } } },
  sel = { m4 = { sight = 1, muzzle = 1, grip = 1, mag = 1 }, ak74 = { sight = 1, muzzle = 1, grip = 1, mag = 1 } },
  -- gun-local spots: optic/iron sight height, muzzle z, grip and long mag positions
  at = { m4 = { oy = 0.105, iron = 0.125, mz = -0.79, gy = -0.055, gz = -0.34, by = -0.30, bz = 0, kick = 0.5 },
         ak74 = { oy = 0.075, iron = 0.078, mz = -0.76, gy = -0.075, gz = -0.30, by = -0.265, bz = -0.11, kick = 0.65 } } }
function MODS.gun() local w = WEAP[PL.wi]; if MODS.sel[w.id] then return w end end
function MODS.apply(i)
  local w = WEAP[i]
  local s = MODS.sel[w.id]
  w.zoomFov = (s.sight == 3) and 25 or 52
  w.kick = MODS.at[w.id].kick * ((s.grip == 2) and 0.7 or 1)
  w.mag = (s.mag == 2) and 45 or 30
  if PL.ammo[i] > w.mag then PL.res[i] = PL.res[i] + PL.ammo[i] - w.mag; PL.ammo[i] = w.mag end
end
function MODS.key()
  local w = MODS.gun()
  if not (MODS.open and w) then return "" end
  local s = MODS.sel[w.id]
  return w.id .. s.sight .. s.muzzle .. s.grip .. s.mag
end
function MODS.draw(it)
  local w = MODS.gun()
  if not (MODS.open and w) then return end
  for r, row in ipairs(MODS.rows) do
    local y = 50 + r * 38
    it[#it + 1] = { type = "rect", x = W / 2 - 100, y = y, w = 200, h = 34, color = "#11161d", alpha = 0.85 }
    it[#it + 1] = { type = "text", x = W / 2, y = y + 10, text = row.n .. ":  " .. row.list[MODS.sel[w.id][row.k]], size = 12, bold = true, center = true, color = "#ffd84a" }
  end
end
function MODS.tap(x, y)
  local w = MODS.gun()
  if not (MODS.open and w) or x < W / 2 - 100 or x > W / 2 + 100 then return false end
  local row = MODS.rows[floor((y - 50) / 38)]
  if not row then return false end
  local s = MODS.sel[w.id]
  s[row.k] = s[row.k] % #row.list + 1
  MODS.apply(PL.wi)
  tone(900, 25, 0.06, "square")
  return true
end
function MODS.place(id, pos, rot, k)
  local s, at = MODS.sel[id], MODS.at[id]
  if not s then return end
  local p, a = rad(rot[1]), rad(rot[2])
  local fx, fy, fz = -sin(a) * cos(p), sin(p), -cos(a) * cos(p)
  local ux, uy, uz = sin(a) * sin(p), cos(p), cos(a) * sin(p)
  local function put(part, y, z, sx, sy, sz)
    SC.vis(part, true)
    SC.set(part, pos[1] + k * (ux * y - fx * z), pos[2] + k * (uy * y - fy * z), pos[3] + k * (uz * y - fz * z),
           rot[1], rot[2], 0, k * sx, k * sy, k * sz)
  end
  if s.sight == 2 then
    put("att_tube", at.oy, -0.02, 0.06, 0.06, 0.06)
    put("att_mount", at.oy - 0.033, -0.02, 0.022, 0.014, 0.05)
    put("att_dot", at.oy, -0.02, 0.005, 0.005, 0.005)
  elseif s.sight == 3 then
    put("att_tube", at.oy, -0.02, 0.07, 0.07, 0.26)
    put("att_mount", at.oy - 0.038, -0.02, 0.022, 0.014, 0.09)
  end
  if s.muzzle == 2 then put("att_muz", 0.015, at.mz, 0.055, 0.055, 0.2) end
  if s.grip == 2 then put("att_grip", at.gy, at.gz, 0.03, 0.09, 0.04) end
  if s.mag == 2 then put("att_mag", at.by, at.bz, 0.03, 0.09, 0.065) end
end

-- ---------- deploy screen ----------
-- global table on purpose: the script is at Lua's limit of 200 locals
DEPLOY = { on = false, sel = "base", cls = 1, prim = { 1, 1, 1, 1 }, clock = 0, box = {},
  classes = { { n = "ASSAULT",  prim = { 1, 5 }, nade = 3, ammo = 1 },
              { n = "ENGINEER", prim = { 1, 5 }, nade = 1, ammo = 1, gadget = 4 },
              { n = "SUPPORT",  prim = { 5, 1 }, nade = 2, ammo = 2, gadget = 6 },
              { n = "RECON",    prim = { 3 },    nade = 2, ammo = 1 } } }

-- called by giveAmmo: the chosen class decides what you carry
function DEPLOY.give()
  local c = DEPLOY.classes[DEPLOY.cls]
  local p = c.prim[DEPLOY.prim[DEPLOY.cls]]
  PL.lo = { p, 2 }
  if c.gadget then PL.lo[3] = c.gadget end
  PL.wi, PL.gren = p, c.nade
  for i = 1, #WEAP do PL.res[i] = WEAP[i].reserve * c.ammo end
end

function DEPLOY.nextWeapon()
  local lo = PL.lo or { 1, 2 }
  for i, w in ipairs(lo) do
    if w == PL.wi then return lo[i % #lo + 1] end
  end
  return lo[1]
end

function DEPLOY.squad()
  local out = {}
  for _, b in ipairs(BOTS) do
    if b.team == "us" then out[#out + 1] = b end
    if #out == 4 then break end
  end
  return out
end

-- centre of a spawn choice, or nil if it cannot be used right now
function DEPLOY.point(sel)
  if sel == "base" then return cw(10), cw(126), "BASE" end
  if (S.prep or 0) > 0 then return nil end
  for _, f in ipairs(FLAGS) do
    if f.id == sel then
      if f.owner ~= "us" or (f.capTeam == "ru" and f.cap > 0) then return nil end
      return cw(f.cx), cw(f.cz), "OBJECTIVE " .. f.id
    end
  end
  for _, b in ipairs(DEPLOY.squad()) do
    if b.name == sel then
      if not b.alive then return nil end
      return b.x, b.z, b.name
    end
  end
  return nil
end

function DEPLOY.open()
  DEPLOY.on, DEPLOY.clock = true, 0
  PL.alive, PL.deadT, PL.scoped, PL.moving = false, 0, false, false
  PL.mount, PL.fly = nil, nil
  U.move, U.look, U.fire, U.mg, U.sx, U.sy = nil, nil, nil, nil, 0, 0
  MODS.open = false
  if not DEPLOY.point(DEPLOY.sel) then DEPLOY.sel = "base" end
  DEPLOY.give()
end

-- camera hovers over the chosen spawn (seen through the live window)
function DEPLOY.tick(dt)
  DEPLOY.clock = DEPLOY.clock + dt
  local x, z = DEPLOY.point(DEPLOY.sel)
  if not x then DEPLOY.sel = "base"; x, z = DEPLOY.point("base") end
  PL.x, PL.z, PL.y = x, z, groundY(x, z)
  PL.camY = PL.y + 24
  PL.yaw = (PL.yaw + dt * 8) % 360
end

function DEPLOY.go()
  local x, z = DEPLOY.point(DEPLOY.sel)
  if not x then DEPLOY.sel = "base"; return end
  local sel = DEPLOY.sel
  DEPLOY.on, MODS.open = false, false
  respawnPlayer()
  if sel ~= "base" then
    for r = 4, 18, 2 do
      for a = 0, 315, 45 do
        local px, pz = x + sin(rad(a)) * r, z + cos(rad(a)) * r
        if not blocked(px, pz) and not TANK.anyBlocks(px, pz, RADIUS) then
          PL.x, PL.z, PL.y = px, pz, groundY(px, pz)
          PL.camY = PL.y + EYE_H
          return
        end
      end
    end
  end
end

function DEPLOY.draw()
  local it = {}
  local function add(o) it[#it + 1] = o end
  local function rect(x, y, w, h, col, a, stroke)
    add({ type = "rect", x = x, y = y, w = w, h = h, color = col, alpha = a, stroke = stroke })
  end
  local function text(x, y, s, size, col, center)
    add({ type = "text", x = x, y = y, text = s, size = size, bold = true, center = center, color = col or "#ffffff" })
  end
  local function dot(x, y, r, col, stroke)
    add({ type = "circle", x = x - r, y = y - r, r = r, color = col, stroke = stroke })
  end
  DEPLOY.box = {}
  local function btn(id, x, y, w, h) DEPLOY.box[#DEPLOY.box + 1] = { id = id, x = x, y = y, w = w, h = h } end

  local pad, lw, rw, bh = 8, 168, 192, 96
  local hx, hy, hw, hh = W - rw - pad, 44, rw, 112
  local bg = "#0b0f14"
  rect(0, 0, hx, H, bg, 0.96)
  rect(hx + hw, 0, W - hx - hw, H, bg, 0.96)
  rect(hx, 0, hw, hy, bg, 0.96)
  rect(hx, hy + hh, hw, H - hy - hh, bg, 0.96)

  -- map
  local availW, availH = W - lw - rw - 4 * pad, H - bh - 2 * pad
  local s = min(availW, availH)
  local mx, my, k = lw + 2 * pad + (availW - s) / 2, pad, s / (GW * CELL)
  rect(mx, my, s, s, "#6d6450")
  for i = 0, 10 do
    local c = (10 + 48 * i - 6) * k
    rect(mx, my + c, s, 12 * k, "#2a2a2e")
    rect(mx + c, my, 12 * k, s, "#2a2a2e")
  end
  for _, r in ipairs(ROCKS) do
    rect(mx + (r[1] - 1) * CELL * k, my + (r[2] - 1) * CELL * k,
         (r[3] - r[1] + 1) * CELL * k, (r[4] - r[2] + 1) * CELL * k, "#b3a58a")
  end
  for _, b in ipairs(BOTS) do
    if b.alive and b.team == "us" then dot(mx + b.x * k, my + b.z * k, 2, "#4ac0ff") end
  end
  for _, b in ipairs(DEPLOY.squad()) do
    if b.alive then dot(mx + b.x * k, my + b.z * k, 3, "#5be07a") end
  end
  for _, tk in ipairs(TANKS) do
    if tk.team == "us" and tk.alive then rect(mx + tk.x * k - 4, my + tk.z * k - 3, 8, 6, "#8fe0ff") end
  end
  local function marker(id, label, wx, wz, col)
    local x, y = mx + wx * k, my + wz * k
    dot(x, y, 10, col)
    text(x, y - 7, label, 11, "#ffffff", true)
    if DEPLOY.sel == id then dot(x, y, 15, "#ffffff", 2) end
    btn("sp:" .. id, x - 17, y - 17, 34, 34)
  end
  marker("base", "H", cw(10), cw(126), "#2f8bff")
  for _, f in ipairs(FLAGS) do
    local col = (f.owner == "us") and "#2f8bff" or ((f.owner == "ru") and "#d8362a" or "#777d85")
    marker(f.id, f.id, cw(f.cx), cw(f.cz), col)
  end

  -- kill feed
  rect(pad, pad, lw, 86, "#141b24")
  text(pad + 8, pad + 6, "[ALL]", 11, "#6fb3ff")
  for i = 1, min(4, #S.feed) do
    local f = S.feed[#S.feed - i + 1]
    text(pad + 8, pad + 8 + i * 15, f.text, 10, f.color)
  end

  -- squad: tap a living mate to spawn on him
  text(pad + lw / 2, 102, "MY SQUAD", 12, "#ffffff", true)
  for i, b in ipairs(DEPLOY.squad()) do
    local y = 120 + (i - 1) * 28
    rect(pad, y, lw, 26, (DEPLOY.sel == b.name) and "#2c4a68" or "#141b24")
    text(pad + 8, y + 6, b.name, 12, b.alive and "#ffffff" or "#6d737b")
    text(pad + lw - 40, y + 7, b.alive and "JOIN" or "DEAD", 10, b.alive and "#5be07a" or "#d8362a")
    btn("sp:" .. b.name, pad, y, lw, 26)
  end
  text(pad + lw / 2, 240, "US " .. S.score.us .. "  -  " .. S.score.ru .. " RU", 12, "#ffffff", true)
  text(pad + lw / 2, 258, (S.prep > 0) and ("WARM-UP " .. math.ceil(S.prep)) or fmtTime(S.time), 12, "#ffd84a", true)

  -- live window
  rect(hx, hy, hw, hh, "#ffffff", 0.7, 2)
  text(hx + 8, hy + 6, "REC", 10, "#ff4a3a")
  local _, _, label = DEPLOY.point(DEPLOY.sel)
  text(hx + hw / 2, hy + hh + 8, label or "BASE", 13, "#8fe0ff", true)

  -- classes and loadout slots
  local bx = lw + 2 * pad
  local bw = W - bx - rw - 2 * pad
  local cw4 = bw / 4
  local c = DEPLOY.classes[DEPLOY.cls]
  for i, cl in ipairs(DEPLOY.classes) do
    local x, y = bx + (i - 1) * cw4, H - bh
    rect(x + 1, y, cw4 - 2, 32, (i == DEPLOY.cls) and "#2b333d" or "#141b24")
    if i == DEPLOY.cls then rect(x + 1, y + 30, cw4 - 2, 3, "#ff8a2a") end
    text(x + cw4 / 2, y + 9, cl.n, 11, "#ffffff", true)
    btn("cls:" .. i, x, y, cw4, 34)
  end
  local slots = { { "PRIMARY", WEAP[c.prim[DEPLOY.prim[DEPLOY.cls]]].name },
                  { "SIDEARM", WEAP[2].name },
                  { "GADGET", c.gadget and WEAP[c.gadget].name or ((c.ammo > 1) and "AMMO x2" or "-") },
                  { "GRENADE", "x" .. c.nade } }
  for i, sl in ipairs(slots) do
    local x, y = bx + (i - 1) * cw4, H - bh + 38
    rect(x + 1, y, cw4 - 2, 50, "#141b24")
    text(x + cw4 / 2, y + 7, sl[1], 9, "#8b95a1", true)
    text(x + cw4 / 2, y + 23, sl[2], 11, "#ffffff", true)
    if i == 1 and #c.prim > 1 then
      text(x + cw4 / 2, y + 38, "tap to change", 8, "#ffd84a", true)
      btn("prim", x, y, cw4, 50)
    end
  end

  -- attachments and deploy
  rect(pad, H - 42, lw, 34, MODS.open and "#2c4a68" or "#18222c")
  text(pad + lw / 2, H - 33, "ATTACHMENTS", 12, "#ffffff", true)
  btn("mods", pad, H - 42, lw, 34)
  rect(hx, H - 64, rw, 56, "#1f5c46")
  text(hx + rw / 2, H - 56, "DEPLOY", 22, "#ffffff", true)
  text(hx + rw / 2, H - 28, "AT " .. (label or "BASE"), 10, "#bfe8d6", true)
  btn("go", hx, H - 64, rw, 56)
  MODS.draw(it)
  return it
end

function DEPLOY.touch(x, y)
  if MODS.tap(x, y) then return end
  for i = #DEPLOY.box, 1, -1 do
    local b = DEPLOY.box[i]
    if x >= b.x and x <= b.x + b.w and y >= b.y and y <= b.y + b.h then
      local id = b.id
      if id == "go" then DEPLOY.go()
      elseif id == "mods" then MODS.open = (not MODS.open) and MODS.gun() ~= nil
      elseif id == "prim" then
        DEPLOY.prim[DEPLOY.cls] = DEPLOY.prim[DEPLOY.cls] % #DEPLOY.classes[DEPLOY.cls].prim + 1
        MODS.open = false
        DEPLOY.give()
      elseif id:sub(1, 4) == "cls:" then
        DEPLOY.cls = tonumber(id:sub(5))
        MODS.open = false
        DEPLOY.give()
      elseif DEPLOY.point(id:sub(4)) then DEPLOY.sel = id:sub(4)
      end
      tone(900, 25, 0.06, "square")
      return
    end
  end
end

local function newMatch()
  ARTY.reset()
  math.randomseed((kb.util and kb.util.now and kb.util.now()) or 1234)
  S = {
    running = true, over = nil, overT = 0, restart = false,
    score = { us = 0, ru = 0 }, time = TIME_LIMIT, prep = PREP.T,
    flagAcc = 0,
    feed = {}, pops = {}, banner = nil, intro = 4.0,
    hurt = 0, flash = 0, shake = 0, nv = false, kills = 0, deaths = 0, hitDir = 0, hitDirT = 0,
  }
  PL.wi, PL.pitch, PL.yaw, PL.bob, PL.recoil, PL.throwCd = 1, 0, 270, 0, 0, 0
  PL.moving, PL.fov = false, BASE_FOV
  PL.hitMark, PL.hitMarkKill, PL.killMark, PL.sinceHit = 0, false, 0, 9
  respawnPlayer()
  makeBots()
  for _, tk in ipairs(TANKS) do tk:reset() end
  HELI.reset()
  KA.reset()
  AA.reset()
  for _, f in ipairs(FLAGS) do
    f.owner = (f.id == "A") and "us" or ((f.id == "D") and "ru" or nil)
    f.cap, f.capTeam = 0, nil
  end
  GR = {}
  U = { sx = 0, sy = 0 }
  hudKeys = {}
  S.grShown = {}
  for i = #RK, 1, -1 do RKFX.stop(RK[i]); RK[i] = nil end
  restoreMap()
  PHYS.reset()
  buildGrid()
  DEPLOY.sel = "base"
  DEPLOY.open()
end

local function endMatch()
  if S.score.us > S.score.ru then S.over = "win" elseif S.score.us < S.score.ru then S.over = "lose" else S.over = "draw" end
  S.overT = 0
  PL.scoped = false
  U.fire, U.mg = nil, nil
  tone(S.over == "win" and 660 or 200, 700, 0.2, "sine")
end

local function playerUpdate(dt)
  PL.prot = max(0, (PL.prot or 0) - dt)
  PL.cool = max(0, (PL.cool or 0) - dt)
  PL.throwCd = max(0, PL.throwCd - dt)
  PL.recoil = max(0, (PL.recoil or 0) - dt * 7)
  PL.hitMark = max(0, (PL.hitMark or 0) - dt)
  PL.sinceHit = (PL.sinceHit or 9) + dt
  if not PL.alive then
    if DEPLOY.on then DEPLOY.tick(dt); return end
    PL.deadT = PL.deadT - dt
    PL.camY = lerp(PL.camY or EYE_H, (PL.y or 0) + 0.45, clamp(dt * 3, 0, 1))
    PL.moving = false
    if PL.deadT <= 0 and not S.over then DEPLOY.open() end
    return
  end
  if PL.fly then
    PL.x, PL.z, PL.y = HELI.x, HELI.z, HELI.y + 2.4
    PL.moving, PL.scoped, PL.hp = false, false, 100
    return
  end
  if PL.mount then
    local tk = PL.mount
    if not tk.alive then dismountTank(PL); return end
    PL.x, PL.z = tk.x, tk.z
    PL.camY = (tk.y or 0) + (tk.CAMY or 3.2)
    local s = tk.ifv and tk.SEATS[PL.seat or 1]
    if s then
      local a = rad(tk.yaw)
      PL.x, PL.z = tk.x - sin(a) * s[1] + cos(a) * s[2], tk.z - cos(a) * s[1] - sin(a) * s[2]
      PL.camY = (tk.y or 0) + s[3] + 0.85 + s[1] * sin(rad(tk.pit or 0))
    end
    PL.moving = false
    PL.scoped = false
    return
  end
  PL.camY = (PL.y or 0) + EYE_H
  local dv = TANK.driven and TANK or (TANK4.driven and TANK4 or nil)
  if dv then dv:drive(dt); return end
  if S.hurt > 0 or (PL.hp < 100) then
    if (PL.sinceHit or 9) > 5 and PL.hp < 100 then PL.hp = min(100, PL.hp + 22 * dt) end
  end
  if PL.reload > 0 then
    PL.reload = PL.reload - dt
    if PL.reload <= 0 then PL.reload = 0; finishReload() end
  end
  -- movement
  local mx, my = U.sx or 0, U.sy or 0
  local mag = sqrt(mx * mx + my * my)
  PL.moving = false
  if U.move and mag >= 0.12 then
    mag = min(mag, 1)
    local fwd, strafe = -my / mag, mx / mag
    local sp = (WALK + (RUN - WALK) * max(0, (mag - 0.75) / 0.25)) * min(mag * 1.15, 1)
    if PL.scoped then sp = sp * 0.5 end
    local a = rad(PL.yaw)
    local fx, fz = -sin(a), -cos(a)
    local rx, rz = cos(a), -sin(a)
    local dx = (fx * fwd + rx * strafe) * sp * dt
    local dz = (fz * fwd + rz * strafe) * sp * dt
    if not blocked(PL.x + dx, PL.z) and not TANK.anyBlocks(PL.x + dx, PL.z, RADIUS) then PL.x = PL.x + dx end
    if not blocked(PL.x, PL.z + dz) and not TANK.anyBlocks(PL.x, PL.z + dz, RADIUS) then PL.z = PL.z + dz end
    PL.y = groundY(PL.x, PL.z)
    PL.moving = true
    PL.bob = (PL.bob or 0) + sp * dt * 2.2
    PL.stepT = (PL.stepT or 0) - dt
    if PL.stepT <= 0 then PL.stepT = 0.42; tone(70 + random() * 25, 40, 0.07, "noise") end
  end
  -- shooting
  local w = weapon()
  if U.fire and PL.reload <= 0 and PL.cool <= 0 then
    if PL.ammo[PL.wi] > 0 then
      if w.auto or PL.firePress then
        playerShoot()
        PL.firePress = false
      end
    else
      if PL.firePress then tone(300, 20, 0.07, "square"); PL.firePress = false end
      startReload()
    end
  end
  if not U.fire then PL.firePress = false end
end

local function frame(ms)
  if not S.running then return end
  if BAKE.tick() then return end
  if S.pendingBuild then
    S.pendingBuild = nil
    if VW.apply then VW.apply() end
    return
  end
  local dt = min(ms / 1000, 0.05)
  toneBudget = 6
  repathBudget = 2

  S.intro = max(0, S.intro - dt)
  S.shake = max(0, S.shake - dt * 1.6)
  S.hurt = max(0, S.hurt - dt * 1.4)
  S.flash = max(0, S.flash - dt * 1.2)
  S.hitDirT = max(0, (S.hitDirT or 0) - dt)
  if S.banner then
    S.banner.t = S.banner.t - dt
    if S.banner.t <= 0 then S.banner = nil end
  end
  for i = #S.feed, 1, -1 do
    local f = S.feed[i]
    f.t = f.t + dt
    if f.t > 6 then table.remove(S.feed, i) end
  end
  for i = #S.pops, 1, -1 do
    local p = S.pops[i]
    p.t = p.t + dt
    if p.t > 1.4 then table.remove(S.pops, i) end
  end
  if S.boom then
    S.boom.t = S.boom.t + dt
    if S.boom.t > 0.3 then S.boom = nil end
  end
  for _, f in ipairs(FXP) do
    if f.life > 0 then f.life = f.life - dt end
  end

  if S.over then
    S.overT = S.overT + dt
    if S.restart then
      newMatch()
      return
    end
  else
    if S.prep <= 0 then S.time = S.time - dt end
    playerUpdate(dt)
    updateGrenades(dt)
    local okB, errB = pcall(BANANA.update, dt)
    if not okB and not BANANA.warned then BANANA.warned = true; kb.log("block_front: bananaking " .. tostring(errB)) end
    updateRockets(dt)
    ARTY.update(dt)
    TOWER.update(dt)
    local okA, errA = pcall(AA.update, dt, weapon())
    if not okA and not AA.warned then AA.warned = true; kb.log("block_front: stinger " .. tostring(errA)) end
    for _, tk in ipairs(TANKS) do tk:update(dt) end
    local okK, errK = pcall(KA.update, dt)
    if not okK and not KA.warned then KA.warned = true; kb.log("block_front: ka52 " .. tostring(errK)) end
    local okH, errH = pcall(HELI.update, dt)
    if not okH and not HELI.warned then HELI.warned = true; kb.log("block_front: apache " .. tostring(errH)) end
    updateDebris(dt)
    -- bot AI level of detail: far bots think every 2nd or 4th tick (with the time they missed), near bots every tick
    S.botFr = (S.botFr or 0) + 1
    local lpx, lpz = PL.x or 0, PL.z or 0
    for _, b in ipairs(BOTS) do
      if b.alive and not b.mount then
        local dx, dz = b.x - lpx, b.z - lpz
        local d2 = dx * dx + dz * dz
        local every = (d2 > 25600) and 4 or ((d2 > 8100) and 2 or 1)
        if every == 1 then
          botUpdate(b, dt + (b.lodAcc or 0)); b.lodAcc = 0
        else
          b.lodAcc = (b.lodAcc or 0) + dt
          if (S.botFr + b.id) % every == 0 then botUpdate(b, min(b.lodAcc, 0.12)); b.lodAcc = 0 end
        end
      else
        botUpdate(b, dt)
      end
    end
    if S.prep > 0 then PREP.tick(dt) else flagUpdate(dt) end
    PHYS.frame(dt)
    if S.score.us >= GOAL or S.score.ru >= GOAL or S.time <= 0 then endMatch() end
  end

  pushAcc = pushAcc + dt
  if pushAcc >= 1 / 30 then
    pushScene(pushAcc)
    pushAcc = 0
  end
  hudAcc = hudAcc + dt
  if hudAcc >= 0.08 then
    hudAcc = 0
    refreshHud(false)
  end
end

local errCount = 0
local function safe(f)
  return function(...)
    local ok, err = pcall(f, ...)
    if not ok and errCount < 12 then
      errCount = errCount + 1
      kb.log("block_front error: " .. tostring(err))
    end
  end
end

-- ---------- beta 77 lightmap bake test (kb.bake) ----------
-- Path-traces the war-city ground and streets in the background, then swaps in the baked pictures.
-- Globals on purpose: this script sits at Lua's limit of 200 locals. BAKE.on = false switches it all off.
BAKE = { on = true, samples = 16, bounces = 1, exposure = 1.3, state = "idle",
  hold = true,   -- true: a bake that is needed runs on a loading screen with all cores; false: in the background on 2 threads
  sky = { top = { 0.43, 0.42, 0.49 }, bottom = { 0.2, 0.15, 0.12 } }, amb = { 0.10, 0.12, 0.15 },
  sun = { dir = { -0.7, -0.45, -0.35 }, color = { 1.0, 0.6, 0.35 }, intensity = 1.0 } }
function BAKE.sig(items, boxes)
  -- a short code of the map and the bake settings: saved pictures are only reused when it matches
  local h = 7
  local function f(v) h = (h * 31 + math.floor(v * 100 + 0.5)) % 2147483629 end
  local function fl(t) for _, v in ipairs(t) do f(v) end end
  for _, it in ipairs(items) do f(it.x); f(it.y); f(it.z); f(it.sx); f(it.sz) end
  for _, bx in ipairs(boxes) do fl(bx.pos); fl(bx.size); f(bx.rot[2]) end
  f(BAKE.samples); f(BAKE.bounces); f(BAKE.exposure)
  fl(BAKE.sky.top); fl(BAKE.sky.bottom); fl(BAKE.amb); fl(BAKE.sun.dir); fl(BAKE.sun.color); f(BAKE.sun.intensity)
  return string.format("%x", h)
end
function BAKE.screen(pct, show)
  layout()
  kb.defineGroup("bakeload", {
    { type = "rect", x = 0, y = 0, w = W, h = H, color = "#11161d" },
    { type = "rect", x = W / 2 - 110, y = H / 2 - 36, w = 220, h = 2, color = "#ffd84a", alpha = 0.3 },
    { type = "text", x = W / 2, y = H / 2 - 26, text = "BLOCK FRONT", size = 26, bold = true, center = true, color = "#ffffff" },
    { type = "text", x = W / 2, y = H / 2 + 8, text = "BAKING LIGHT... " .. pct .. "%", size = 12, bold = true, center = true, color = "#ffd84a" },
    { type = "text", x = W / 2, y = H / 2 + 28, text = "SAVED FOR THE NEXT START", size = 10, center = true, color = "#9aa3ad" },
    { type = "rect", x = W / 2 - 110, y = H / 2 + 46, w = 220, h = 3, color = "#ffffff", alpha = 0.2 },
    { type = "rect", x = W / 2 - 110, y = H / 2 + 46, w = math.max(1, 2.2 * pct), h = 3, color = "#ffd84a" },
  })
  if show then kb.overlay({ { type = "group", key = "bakeload" } }) end
end
function BAKE.rgb(c)
  local r, g, b = tostring(c or ""):match("^#(%x%x)(%x%x)(%x%x)")
  if not r then return { 0.5, 0.5, 0.5 } end
  return { tonumber(r, 16) / 255, tonumber(g, 16) / 255, tonumber(b, 16) / 255 }
end
function BAKE.setup()
  local boxes, items = {}, {}
  for _, o in ipairs(STATIC) do
    local pos, sc, m = o.pos, o.scale, o.model
    if pos and sc and o.visible ~= false and pos[2] > -10 then
      local id = tostring(o.id)
      local yaw = (o.rot and o.rot[2]) or 0
      if m == "box" and (id:find("^ground") or id:find("^road")) and yaw % 180 == 0 then
        local isG = id:find("^ground") ~= nil
        items[#items + 1] = { id = o.id, name = (isG and "ground" or "road") .. #items, g = isG, x = pos[1], y = pos[2] + sc[2] / 2,
          z = pos[3], sx = sc[1], sz = sc[3], col = o.material and o.material.color }
      elseif (m == "box" or (type(m) == "string" and m:find("^wc_"))) and sc[2] >= 0.25 then
        local cy = (m == "box") and pos[2] or (pos[2] + sc[2] / 2)
        local r = o.rot
        boxes[#boxes + 1] = { pos = { pos[1], cy, pos[3] }, size = { sc[1] / 2, sc[2] / 2, sc[3] / 2 },
          rot = { (r and r[1]) or 0, (r and r[2]) or 0, (r and r[3]) or 0 } }
      end
    end
  end
  local ng = 0
  for _, it in ipairs(items) do if it.g then ng = ng + 1 end end
  local nr = #items - ng
  if ng == 0 then error("no ground object found") end
  if #items > 31 then error("too many ground and road pieces: " .. #items) end
  if #boxes > 30000 then error("too many boxes: " .. #boxes) end
  local gs = 512
  if ng * 262144 + nr * 32768 > 1048576 then gs = 256 end
  if ng * 65536 + nr * 32768 > 1048576 then error("too many road pieces: " .. nr) end
  -- saved pictures: the name carries the map code, so a changed map or setting never reuses an old picture
  local sig = BAKE.sig(items, boxes)
  local cached = true
  for _, it in ipairs(items) do
    it.name = it.name .. "_" .. sig
    it.path = kb.bake.load(it.name)
    if not it.path then cached = false end
  end
  if cached then
    BAKE.items, BAKE.state = items, "done"
    BAKE.apply()
    kb.log(string.format("bake test: loaded %d saved pictures (map code %s), no bake needed", #items, sig))
    return
  end
  for _, it in ipairs(items) do it.path = nil end   -- a partly saved set is baked again as a whole
  local b = kb.bake.create({ samples = BAKE.samples, bounces = BAKE.bounces, threads = BAKE.hold and 0 or 2, exposure = BAKE.exposure, smooth = 1,
    sky = BAKE.sky, ambient = BAKE.amb })
  if not b then error("kb.bake.create gave nothing") end
  BAKE.b = b
  for _, it in ipairs(items) do
    local w, h = gs, gs
    if not it.g then
      if it.sx >= it.sz then w, h = 1024, 32 else w, h = 32, 1024 end
    end
    kb.bake.addSurface(b, it.name, { origin = { it.x - it.sx / 2, it.y, it.z + it.sz / 2 }, u = { it.sx, 0, 0 }, v = { 0, 0, -it.sz },
      albedo = BAKE.rgb(it.col), width = w, height = h })
  end
  for i = 1, #boxes, 5000 do
    local part = {}
    for j = i, math.min(i + 4999, #boxes) do part[#part + 1] = boxes[j] end
    kb.bake.addBoxes(b, part, { albedo = { 0.5, 0.5, 0.5 } })
  end
  kb.bake.addLight(b, { type = "sun", dir = BAKE.sun.dir, color = BAKE.sun.color, intensity = BAKE.sun.intensity })   -- the scene's own sun
  if not kb.bake.run(b) then error("kb.bake.run refused") end
  BAKE.items, BAKE.state, BAKE.n, BAKE.polls, BAKE.pct = items, "baking", 0, 0, 0
  kb.log(string.format("bake test: started (map code %s), %d surfaces (%d ground, %d road), %d boxes, %d samples, %d bounces, %s",
    sig, #items, ng, nr, #boxes, BAKE.samples, BAKE.bounces, BAKE.hold and "loading screen, all cores but one" or "background, 2 threads"))
  if BAKE.hold then
    BAKE.holding = true
    pcall(BAKE.screen, 0, true)
  end
end
function BAKE.send()
  if BAKE.objs and kb.scene then kb.scene("world", { objects = BAKE.objs }) end
end
function BAKE.apply()
  local objs = {}
  for _, it in ipairs(BAKE.items) do
    local path = it.path or kb.bake.texture(BAKE.b, it.name)
    if path then
      objs["bk_" .. it.name] = { model = "plane", pos = { it.x, it.y, it.z }, scale = { it.sx, 1, it.sz },
        material = { texture = path, unlit = true } }
      objs[it.id] = { visible = false }   -- the old lit box under it
    end
  end
  BAKE.objs = objs
  BAKE.send()
end
function BAKE.finish()   -- leave the loading screen: the world is rebuilt and BAKE.begin() pushes the pictures
  if not BAKE.holding then return end
  BAKE.holding = false
  if VW.apply then VW.apply() end
end
function BAKE.poll()
  local s = kb.bake.status(BAKE.b)
  if not s then return end
  if s.state == "baking" then
    BAKE.polls = (BAKE.polls or 0) + 1
    if BAKE.holding then
      local p = math.floor((tonumber(s.progress) or 0) * 100)
      if p ~= BAKE.pct then BAKE.pct = p; pcall(BAKE.screen, p, false) end
      if BAKE.polls > 400 then   -- a few minutes: give up so the game can never stay stuck on the loading screen
        kb.bake.cancel(BAKE.b)
        BAKE.state = "failed"
        kb.log("bake test: gave up, it took too long")
        BAKE.finish()
      end
    end
    return
  end
  if s.state == "ready" then
    BAKE.state = "done"
    kb.log(string.format("bake test: ready in %s ms, %s Mrays/s, %s rays, %s triangles, %s threads",
      tostring(s.ms), tostring(s.mrays), tostring(s.rays), tostring(s.triangles), tostring(s.threads)))
    local saved = 0
    for _, it in ipairs(BAKE.items) do
      local ok, res = pcall(kb.bake.save, BAKE.b, it.name)
      if ok and res ~= false then saved = saved + 1 end
    end
    kb.log(string.format("bake test: saved %d of %d pictures for the next start", saved, #BAKE.items))
    BAKE.apply()
    kb.toast("Lightmap baked in " .. string.format("%.1f", (tonumber(s.ms) or 0) / 1000) .. " s")
  else
    BAKE.state = "failed"
    kb.log("bake test: " .. tostring(s.state) .. " " .. tostring(s.error))
  end
  BAKE.finish()
end
function BAKE.tick()   -- true while the loading screen holds the game
  if BAKE.state == "baking" then
    BAKE.n = (BAKE.n or 0) + 1
    if BAKE.n % 20 == 0 then
      local ok, err = pcall(BAKE.poll)
      if not ok then
        BAKE.state = "failed"
        kb.log("bake test error: " .. tostring(err))
        pcall(BAKE.finish)
      end
    end
  end
  return BAKE.holding
end
function BAKE.begin()
  if not BAKE.on or DESERT or TERR.on or not STATIC then return end
  if BAKE.static ~= STATIC then   -- a new map: forget the old bake
    if BAKE.b and kb.bake then pcall(kb.bake.destroy, BAKE.b) end
    BAKE.static, BAKE.b, BAKE.state, BAKE.objs, BAKE.items, BAKE.holding = STATIC, nil, "idle", nil, nil, false
  end
  if BAKE.state == "done" then BAKE.send(); return end   -- the scene was rebuilt: push the pictures again
  if BAKE.state == "baking" and BAKE.holding then pcall(BAKE.screen, BAKE.pct or 0, true); return end   -- the screen was reopened mid bake
  if BAKE.state ~= "idle" then return end
  if not (kb.supports and kb.supports("bake") and kb.bake) then
    BAKE.state = "off"
    kb.log("bake test: this build has no kb.bake")
    return
  end
  BAKE.state = "setup"
  local ok, err = pcall(BAKE.setup)
  if not ok then BAKE.state = "failed"; kb.log("bake test failed: " .. tostring(err)) end
end

local function startRender()
  if not STATIC then
    FXP = {}
    for i = 1, FXN do FXP[i] = { x = 0, y = -50, z = 0, size = 0.15, color = "#ffd27a", life = 0, dirty = false } end
    STATIC = buildStatic()
  end
  readConfig()
  streamPrime()
  layout()
  BTN.restart = { W / 2, H * 0.72, 46 }
  BTN.heli = { W / 2 - 56, H / 2 + 92, 44 }
  BTN.skip = { W / 2 + 56, H / 2 + 92, 34 }
  refreshHud(true)
  for id in pairs(SC.cache) do SC.send[id] = true end   -- the layer is rebuilt: push every object again
  SC.cam, SC.uni = {}, {}
  local world = { type = "gl", id = "world", fps = 30, scale = VW.resScale, clear = DESERT and "#f4f4f2" or "#46414a", depth = true, scene = buildScene() }
  if VW.resLock then world.autoQuality = false; world.minScale = VW.resScale end   -- locked: the engine never lowers it
  kb.overlay({
    world,
    { type = "gl", id = "fx", fps = 5, scale = 0.25, frag = FX, uniforms = fxUniforms() },
    { type = "group", key = "hud_top" },
    { type = "group", key = "hud_cmp" },
    { type = "group", key = "hud_bot" },
    { type = "group", key = "hud_fx" },
    { type = "group", key = "hud_aa" },
    { type = "group", key = "hud_btn" },
    { type = "group", key = "joy" },
  })
  if DEBUG then kb.glDebug(true) end
  pcall(BAKE.begin)
end
VW.apply = startRender

local function onScreen(e)
  if e.open then
    if not kb.supports("scene3d") then
      kb.toast("Block Front needs a build with the 3D scene engine")
      kb.screenClose()
      return
    end
    -- loading screen: shown at once, the heavy world build happens on the next frame
    layout()
    kb.defineGroup("loading", {
      { type = "rect", x = 0, y = 0, w = W, h = H, color = "#11161d" },
      { type = "rect", x = W / 2 - 110, y = H / 2 - 36, w = 220, h = 2, color = "#ffd84a", alpha = 0.3 },
      { type = "text", x = W / 2, y = H / 2 - 26, text = "BLOCK FRONT", size = 26, bold = true, center = true, color = "#ffffff" },
      { type = "text", x = W / 2, y = H / 2 + 8, text = "BUILDING BATTLEFIELD...", size = 12, bold = true, center = true, color = "#ffd84a" },
    })
    kb.overlay({ { type = "group", key = "loading" } })
    if not started or S.over then
      initTerrain()
      loadBattlefield()
      newMatch()
      started = true   -- newMatch() above already built the grids and baked the navmesh once
    end
    S.running = true
    S.pendingBuild = true
    U = { sx = 0, sy = 0 }
    kb.captureTouches(true, { exit = "topEnd" })
  else
    if S then S.running = false end
    kb.captureTouches(false)
    kb.clearOverlay()
    PHYS.shutdown()
    kb.stopAudio()
    TSND.eng = {}
    TSND.shots = {}
  end
end

-- ---------- map select screen ----------
PICK = { on = false, go = onScreen }
function PICK.show()
  layout()
  PICK.on = true
  local g = { { type = "rect", x = 0, y = 0, w = W, h = H, color = "#11161d" },
    { type = "text", x = W / 2, y = H * 0.12, text = "SELECT MAP", size = 26, bold = true, center = true, color = "#ffffff" } }
  for i, c in ipairs({ { "WAR CITY", "500 m - streets and towers", "#3b4250" }, { "DESERT", "250 m - village, ridge, riverbed", "#a8845a" } }) do
    local x = (i == 1) and W * 0.07 or W * 0.52
    g[#g + 1] = { type = "rect", x = x, y = H * 0.28, w = W * 0.41, h = H * 0.52, color = c[3] }
    g[#g + 1] = { type = "text", x = x + W * 0.205, y = H * 0.50, text = c[1], size = 24, bold = true, center = true, color = "#ffffff" }
    g[#g + 1] = { type = "text", x = x + W * 0.205, y = H * 0.62, text = c[2], size = 12, center = true, color = "#ffffff" }
  end
  kb.defineGroup("pick", g)
  kb.overlay({ { type = "group", key = "pick" } })
end
function PICK.screen(e)
  if e.open and kb.supports("scene3d") then
    kb.captureTouches(true, { exit = "topEnd" })
    PICK.show()
  else
    PICK.on = false
    PICK.go(e)
  end
end
function PICK.touch(t)
  if not PICK.on then return onTouch(t) end
  if t.type ~= "up" or t.y < H * 0.28 or t.y > H * 0.80 then return end
  PICK.on = false
  DESERT = t.x > W / 2
  MAPW = { objs = {}, cell = {}, roof = {}, cells = {}, on = false }
  STATIC, started = nil, false
  PICK.go({ open = true })
end
kb.on("frame", safe(frame))
kb.on("touch", safe(PICK.touch))
kb.on("screen", safe(PICK.screen))
kb.addButton({
  id = "play", title = "Block Front", icon = "🪖", toolbar = true,
  onClick = function() kb.screenOpen({ keys = false }) end,
})
