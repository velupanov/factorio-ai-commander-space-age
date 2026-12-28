
local util = {}

---------------------------------------------------------------------------
---------------------------------------------------------------------------

local D = defines.direction

util.DIR_BY_NAME = {
  north = D.north, northnortheast = D.northnortheast, northeast = D.northeast,
  eastnortheast = D.eastnortheast, east = D.east, eastsoutheast = D.eastsoutheast,
  southeast = D.southeast, southsoutheast = D.southsoutheast, south = D.south,
  southsouthwest = D.southsouthwest, southwest = D.southwest, westsouthwest = D.westsouthwest,
  west = D.west, westnorthwest = D.westnorthwest, northwest = D.northwest,
  northnorthwest = D.northnorthwest,
  n = D.north, e = D.east, s = D.south, w = D.west,
}

util.DIR_NAME = {}
for name, value in pairs(D) do util.DIR_NAME[value] = name end

util.WALK_DIRS = { D.east, D.southeast, D.south, D.southwest, D.west, D.northwest, D.north, D.northeast }

function util.parse_direction(v)
  if v == nil then return D.north end
  if type(v) == "number" then
    local d = math.floor(v)
    if util.DIR_NAME[d] == nil then error("Invalid direction " .. tostring(v) .. " (expected 0 to 15)") end
    return d
  end
  local d = util.DIR_BY_NAME[string.lower(tostring(v))]
  if d == nil then error("Unknown direction name " .. tostring(v)) end
  return d
end

function util.is_east_west(d)
  return d == D.east or d == D.west
end

---------------------------------------------------------------------------
---------------------------------------------------------------------------

function util.pos(p)
  if p == nil then error("Missing coordinates") end
  local x = p.x or p[1]
  local y = p.y or p[2]
  if type(x) ~= "number" or type(y) ~= "number" then error("Invalid coordinates") end
  return { x = x, y = y }
end

function util.dist2(a, b)
  local dx, dy = a.x - b.x, a.y - b.y
  return dx * dx + dy * dy
end

function util.dist(a, b)
  return math.sqrt(util.dist2(a, b))
end

function util.round(n, digits)
  local m = 10 ^ (digits or 0)
  return math.floor(n * m + 0.5) / m
end

function util.area_around(p, r)
  return { left_top = { x = p.x - r, y = p.y - r }, right_bottom = { x = p.x + r, y = p.y + r } }
end

function util.area(a)
  local lt = a.left_top or a[1]
  local rb = a.right_bottom or a[2]
  return { left_top = util.pos(lt), right_bottom = util.pos(rb) }
end

function util.box_expand(b, m)
  return {
    left_top = { x = b.left_top.x - m, y = b.left_top.y - m },
    right_bottom = { x = b.right_bottom.x + m, y = b.right_bottom.y + m },
  }
end

function util.box_contains(b, p)
  return p.x >= b.left_top.x and p.x <= b.right_bottom.x and p.y >= b.left_top.y and p.y <= b.right_bottom.y
end

function util.box_center(b)
  return { x = (b.left_top.x + b.right_bottom.x) / 2, y = (b.left_top.y + b.right_bottom.y) / 2 }
end

function util.entity_box(proto, position, direction)
  local cb = proto.collision_box
  local x1, y1, x2, y2 = cb.left_top.x, cb.left_top.y, cb.right_bottom.x, cb.right_bottom.y
  if direction == D.east then
    x1, y1, x2, y2 = -y2, x1, -y1, x2
  elseif direction == D.south then
    x1, y1, x2, y2 = -x2, -y2, -x1, -y1
  elseif direction == D.west then
    x1, y1, x2, y2 = y1, -x2, y2, -x1
  elseif direction ~= nil and direction ~= D.north then
    local a = direction * math.pi / 8
    local c, sn = math.cos(a), math.sin(a)
    local xs = { x1 * c - y1 * sn, x1 * c - y2 * sn, x2 * c - y1 * sn, x2 * c - y2 * sn }
    local ys = { x1 * sn + y1 * c, x1 * sn + y2 * c, x2 * sn + y1 * c, x2 * sn + y2 * c }
    x1, x2 = math.min(xs[1], xs[2], xs[3], xs[4]), math.max(xs[1], xs[2], xs[3], xs[4])
    y1, y2 = math.min(ys[1], ys[2], ys[3], ys[4]), math.max(ys[1], ys[2], ys[3], ys[4])
  end
  return {
    left_top = { x = position.x + x1, y = position.y + y1 },
    right_bottom = { x = position.x + x2, y = position.y + y2 },
  }
end

function util.walk_direction(dx, dy)
  local angle = math.atan2(dy, dx)
  local oct = math.floor((angle + math.pi / 8) / (math.pi / 4)) % 8
  return util.WALK_DIRS[oct + 1]
end

---------------------------------------------------------------------------
---------------------------------------------------------------------------

function util.contents_to_map(contents)
  local out = {}
  if not contents then return out end
  for k, v in pairs(contents) do
    if type(v) == "table" then
      out[v.name] = (out[v.name] or 0) + (v.count or 0)
    else
      out[k] = (out[k] or 0) + v
    end
  end
  return out
end

function util.top_n(map, n)
  local arr = {}
  for k, v in pairs(map) do arr[#arr + 1] = { k, v } end
  table.sort(arr, function(a, b)
    if a[2] == b[2] then return a[1] < b[1] end
    return a[2] > b[2]
  end)
  local out = {}
  for i = 1, math.min(n, #arr) do out[arr[i][1]] = arr[i][2] end
  return out
end

function util.item_to_place(entity_name)
  local proto = prototypes.entity[entity_name]
  if not proto then return nil end
  local items = proto.items_to_place_this
  if not items or not items[1] then return nil end
  local it = items[1]
  return it.name, it.count or 1
end

---------------------------------------------------------------------------
---------------------------------------------------------------------------

function util.try_get(obj, key)
  local ok, v = pcall(function() return obj[key] end)
  if ok then return v end
  return nil
end

function util.recipe_categories(recipe_proto)
  local cats = util.try_get(recipe_proto, "categories")
  if cats then return cats end
  local c = util.try_get(recipe_proto, "category")
  if c then return { c } end
  return { "crafting" }
end

function util.crafting_speed(entity_proto)
  local ok, v = pcall(function() return entity_proto.get_crafting_speed() end)
  if ok and v then return v end
  return util.try_get(entity_proto, "crafting_speed") or 1
end

function util.flow_count(stats, name, category, precision, count)
  local req = { name = name, category = category, precision_index = precision }
  if count then req.count = true end
  local ok, v = pcall(function()
    return stats.get_flow_count(req)
  end)
  if ok then return v end
  local legacy = { name = name, input = (category == "input"), precision_index = precision }
  if count then legacy.count = true end
  ok, v = pcall(function()
    return stats.get_flow_count(legacy)
  end)
  if ok then return v end
  return 0
end

function util.sorted_keys(t)
  local keys = {}
  if type(t) ~= "table" then return keys end
  for k, _ in pairs(t) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b)
    local ta, tb = type(a), type(b)
    if ta == tb then return a < b end
    return ta < tb
  end)
  return keys
end

---------------------------------------------------------------------------
---------------------------------------------------------------------------

util.DEFAULT_CONFIG = {
  force = "player",
  surface = "nauvis",
  build_mode = "ghost",              -- character / ghost / instant
  build_mode_from_game = false,
  max_events = 256,
  damage_cooldown_ticks = 1800,
  power_check_interval = 300,
  power_threshold = 0.85,
  power_cooldown_ticks = 1800,
  build_budget_per_tick = 40,
  char_build_interval = 4,
  max_job_entities = 32000,
  human_margin = 2,
  allow_unstuck_teleport = true,
  allow_cheats = false,
  instant_research = false,
  auto_craft = true,
  free_materials = false,
  auto_supply = true,
  auto_refuel = false,
  defend = true,
  threat_radius = 18,
  flee_health = 0.35,
  auto_respawn_ticks = 600,
  supply_radius = 48,
  supply_far_radius = 1200,
  low_ammo = 10,
  chat_prefix = "[Engineer]",
  chat_color = { r = 0.35, g = 0.85, b = 1, a = 1 },
  chat_ack = true,
  agent_color = { r = 0.1, g = 0.8, b = 1, a = 1 },
  default_zone_size = 64,
  out_chunk_size = 16000,
  rid_cache = 16,
}

local MOD_SETTING_MAP = {
  ["fai-build-mode"] = function(v) v = tostring(v); if v == "character_free" then return "build_mode", "character" end return "build_mode", v end,
  ["fai-human-margin"] = function(v) return "human_margin", tonumber(v) or 2 end,
  ["fai-allow-cheats"] = function(v) return "allow_cheats", v == true end,
  ["fai-auto-supply"] = function(v) return "auto_supply", v == true end,
  ["fai-auto-craft"] = function(v) return "auto_craft", v == true end,
  ["fai-defend"] = function(v) return "defend", v == true end,
  ["fai-auto-respawn-seconds"] = function(v) return "auto_respawn_ticks", math.max(0, math.floor((tonumber(v) or 10) * 60)) end,
  ["fai-chat-prefix"] = function(v) return "chat_prefix", tostring(v) end,
}

local function copy_default(v)
  if type(v) ~= "table" then return v end
  local out = {}
  for _, k in ipairs(util.sorted_keys(v)) do out[k] = v[k] end
  return out
end

function util.apply_mod_settings(only_name, only_missing)
  if not (settings and settings.global) then return end
  storage.config = storage.config or {}
  if only_name then
    local mapper = MOD_SETTING_MAP[only_name]
    local s = mapper and settings.global[only_name]
    if s then
      local k, val = mapper(s.value)
      storage.config[k] = val
      if only_name == "fai-build-mode" then storage.config.free_materials = (tostring(s.value) == "character_free") end
    end
    return
  end
  for _, sname in ipairs(util.sorted_keys(MOD_SETTING_MAP)) do
    local mapper = MOD_SETTING_MAP[sname]
    local s = settings.global[sname]
    if s then
      local k, val = mapper(s.value)
      if not only_missing or storage.config[k] == nil then
        storage.config[k] = val
        if sname == "fai-build-mode" then storage.config.free_materials = (tostring(s.value) == "character_free") end
      end
    end
  end
end

local function mark_build_mode_from_game()
  if storage.config.build_mode_from_game ~= nil then return end
  local s = settings and settings.global and settings.global["fai-build-mode"]
  if s and tostring(s.value) ~= util.DEFAULT_CONFIG.build_mode then
    local v = tostring(s.value)
    storage.config.build_mode = (v == "character_free") and "character" or v
    storage.config.free_materials = (v == "character_free")
    storage.config.build_mode_from_game = true
  end
end

function util.on_build_mode_setting_changed()
  storage.config = storage.config or {}
  storage.config.build_mode_from_game = true
end

function util.effective_build_mode()
  local cfg = storage.config or util.DEFAULT_CONFIG
  if cfg.build_mode == "character" and cfg.free_materials == true then
    return "character_free"
  end
  return tostring(cfg.build_mode or util.DEFAULT_CONFIG.build_mode)
end

function util.set_build_mode(mode, from_game)
  local m = tostring(mode or "")
  if m ~= "ghost" and m ~= "character" and m ~= "character_free" and m ~= "instant" then
    error("Unknown build mode " .. m .. " (ghost / character / character_free / instant)")
  end
  storage.config = storage.config or {}
  storage.config.build_mode = (m == "character_free") and "character" or m
  storage.config.free_materials = (m == "character_free")
  storage.config.build_mode_from_game = (from_game == true)
  if from_game == true and settings and settings.global and settings.global["fai-build-mode"] then
    if tostring(settings.global["fai-build-mode"].value) ~= m then
      pcall(function() settings.global["fai-build-mode"] = { value = m } end)
      storage.config.build_mode_from_game = true
    end
  end
  return {
    build_mode = storage.config.build_mode,
    effective_build_mode = util.effective_build_mode(),
    free_materials = storage.config.free_materials == true,
    build_mode_from_game = storage.config.build_mode_from_game == true,
  }
end

function util.init_config(is_fresh_init)
  storage.config = storage.config or {}
  mark_build_mode_from_game()
  local keys = util.sorted_keys(util.DEFAULT_CONFIG)
  if is_fresh_init then
    for _, k in ipairs(keys) do
      if storage.config[k] == nil then storage.config[k] = copy_default(util.DEFAULT_CONFIG[k]) end
    end
    util.apply_mod_settings(nil, false)
  else
    util.apply_mod_settings(nil, true)
    for _, k in ipairs(keys) do
      if storage.config[k] == nil then storage.config[k] = copy_default(util.DEFAULT_CONFIG[k]) end
    end
  end
end

function util.set_config(args)
  storage.config = storage.config or {}
  local src = args or {}
  local keys = util.sorted_keys(src)
  for _, k in ipairs(keys) do
    local v = src[k]
    if util.DEFAULT_CONFIG[k] == nil then error("Unknown option " .. tostring(k)) end
    if type(v) ~= type(util.DEFAULT_CONFIG[k]) then error("Invalid type for " .. k) end
    if k == "build_mode" then
      if v ~= "ghost" and v ~= "character" and v ~= "character_free" and v ~= "instant" then
        error("Unknown build mode " .. tostring(v))
      end
    end
  end
  local changed = {}
  for _, k in ipairs(keys) do
    if k == "build_mode" and src[k] == "character_free" then
      storage.config.build_mode = "character"
      storage.config.free_materials = true
      changed[#changed + 1] = "build_mode"
      if src.free_materials == nil then changed[#changed + 1] = "free_materials" end
    else
      storage.config[k] = src[k]
      changed[#changed + 1] = k
    end
  end
  return { changed = changed, config = storage.config }
end

function util.cfg()
  return storage.config
end

function util.force(name)
  local fname = name or storage.config.force
  local f = game.forces[fname]
  if not f then error("Unknown force " .. tostring(fname)) end
  return f
end

function util.surface(s)
  local surf = game.get_surface(s or storage.config.surface)
  if not surf then error("Unknown surface " .. tostring(s or storage.config.surface)) end
  return surf
end

return util
