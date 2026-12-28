-- Only a filtered, numbered inventory of a blueprint leaves the game. Keep
-- settings, tags, connections and the encoded blueprint local to the session.
local util = require("modules.util")
local S = require("modules.materials")
local D = {}
local drafts, seq = {}, 0
local families = {
  { "assembling-machine-1", "assembling-machine-2", "assembling-machine-3" },
  { "transport-belt", "fast-transport-belt", "express-transport-belt", "turbo-transport-belt" },
  { "underground-belt", "fast-underground-belt", "express-underground-belt", "turbo-underground-belt" },
  { "splitter", "fast-splitter", "express-splitter", "turbo-splitter" },
  { "inserter", "fast-inserter", "bulk-inserter" },
  { "wooden-chest", "iron-chest", "steel-chest" },
  { "small-electric-pole", "medium-electric-pole" },
  { "stone-furnace", "steel-furnace" },
}
local family = {}
for _, list in ipairs(families) do
  for _, name in ipairs(list) do
    family[name] = list
  end
end
local function export(bp)
  if not bp or not bp.is_blueprint_setup() then
    return
  end
  if bp.get_blueprint_entity_count() > 500 or next(bp.get_blueprint_tiles() or {}) then
    return
  end
  local code = bp.object_name == "LuaRecord" and bp.export_record() or bp.export_stack()
  if code and #code < 2000000 then
    return code
  end
end
local function load(code)
  if not code or code:sub(1, 1) ~= "0" then
    return
  end
  local data = helpers.json_to_table(helpers.decode_string(code:sub(2)))
  if data and data.blueprint and data.blueprint.entities and #data.blueprint.entities > 0 then
    return data
  end
end
local function temporary(code, fn)
  local inv = game.create_inventory(1)
  local ok, result = pcall(function()
    if inv[1].import_stack(code) ~= 0 then
      return nil
    end
    return fn(inv[1])
  end)
  inv.destroy()
  if ok then
    return result
  end
end
local function supported(p, e, name)
  if e.name == name then
    return true
  end
  local item = util.item_to_place(name)
  local proto = prototypes.entity[name]
  local prev = prototypes.entity[e.name]
  if
    not proto
    or not family[name]
    or family[name] ~= family[e.name]
    or not item
    or not p.force.recipes[item]
    or not p.force.recipes[item].enabled
  then
    return false
  end
  if proto.tile_width ~= prev.tile_width or proto.tile_height ~= prev.tile_height then
    return false
  end
  if e.items and next(e.items) or (e.quality or "normal") ~= "normal" then
    return false
  end
  if e.recipe and not S.recipe(p.force, e.recipe, name) then
    return false
  end
  if prev.type == "container" and (e.bar or e.filters) then
    return false
  end
  if
    prev.type == "electric-pole" and proto.get_max_wire_distance("normal") < prev.get_max_wire_distance("normal")
  then
    return false
  end
  if prev.type == "underground-belt" and proto.max_underground_distance < prev.max_underground_distance then
    return false
  end
  return true
end
-- Endpoints are geometric hints. An open end may be an intentional interface
-- to the player's factory. Infer only vanilla one-tile belts and short arms.
local steps = { [0] = { 0, -1 }, [4] = { 1, 0 }, [8] = { 0, 1 }, [12] = { -1, 0 } }
local function endpoints(bp)
  local occupied, by_id = {}, {}
  for _, e in ipairs(bp.entities) do
    local proto = prototypes.entity[e.name]
    local w, h = proto.tile_width, proto.tile_height
    if (e.direction or 0) % 8 == 4 then
      w, h = h, w
    end
    for i = 0, w - 1 do
      for j = 0, h - 1 do
        occupied[math.floor(e.position.x - w / 2 + 0.01) + i .. ":" .. (math.floor(e.position.y - h / 2 + 0.01) + j)] =
          e.entity_number
      end
    end
  end
  local arms, belts = 0, 0
  for _, e in ipairs(bp.entities) do
    local d = steps[e.direction or 0]
    if d then
      local x, y = math.floor(e.position.x), math.floor(e.position.y)
      local front = occupied[(x + d[1]) .. ":" .. (y + d[2])]
      local back = occupied[(x - d[1]) .. ":" .. (y - d[2])]
      if family[e.name] == families[5] then
        by_id[e.entity_number] = { pickup = front, drop = back }
        if not front or not back then
          arms = arms + 1
        end
      elseif family[e.name] == families[2] then
        by_id[e.entity_number] = { forward = front }
        if not front then
          belts = belts + 1
        end
      end
    end
  end
  return by_id, arms, belts
end
local function describe(p, data, offset)
  local report = { total = #data.blueprint.entities, need = {}, rows = {}, locked = {}, by_name = {} }
  local links, arms, belts = endpoints(data.blueprint)
  report.open_arms, report.open_belts = arms, belts
  for i, e in ipairs(data.blueprint.entities) do
    local item, n = util.item_to_place(e.name)
    if item then
      report.need[item] = (report.need[item] or 0) + n
      if p.force.recipes[item] and not p.force.recipes[item].enabled then
        report.locked[item] = true
      end
    end
    report.by_name[e.name] = (report.by_name[e.name] or 0) + 1
    if i > offset and #report.rows < 64 then
      local choices = {}
      for _, name in ipairs(family[e.name] or {}) do
        if name ~= e.name and supported(p, e, name) then
          choices[#choices + 1] = name
        end
      end
      local link = links[e.entity_number] or {}
      report.rows[#report.rows + 1] = {
        pickup = link.pickup,
        drop = link.drop,
        forward = link.forward,
        id = e.entity_number,
        name = e.name,
        x = e.position.x,
        y = e.position.y,
        direction = e.direction or 0,
        recipe = e.recipe,
        choices = choices,
      }
    end
  end
  if offset + 64 < report.total then
    report.next_offset = offset + 64
  end
  return report
end
local function shift(n)
  return type(n) == "number" and n % 1 == 0 and math.abs(n) <= 32
end
local function turn(n)
  return n == 0 or n == 4 or n == 8 or n == 12
end
local function revise(p, data, a)
  local bp = data.blueprint
  local modified, ids, max = {}, {}, 0
  local profile = a.profile or "fit"
  if profile ~= "fit" and profile ~= "upgrade" and profile ~= "economy" then
    return
  end
  local locked_belts = false
  for _, e in ipairs(bp.entities) do
    if prototypes.entity[e.name].type == "underground-belt" and profile == "economy" then
      locked_belts = true
    end
  end
  local function replace(e, name)
    if not supported(p, e, name) then
      return false
    end
    if e.name ~= name then
      modified[e.entity_number] = true
      e.name = name
    end
    return true
  end
  for _, e in ipairs(bp.entities) do
    ids[e.entity_number] = e
    max = math.max(max, e.entity_number)
    local f = family[e.name]
    local belt = f == families[2] or f == families[3] or f == families[4]
    if profile ~= "fit" and f and (not belt or not locked_belts) and f ~= families[6] then
      for i = 1, #f do
        local name = f[profile == "upgrade" and #f + 1 - i or i]
        if replace(e, name) then
          break
        end
      end
    end
  end
  if type(a.edits or {}) ~= "table" or #(a.edits or {}) > 64 then
    return
  end
  for _, change in ipairs(a.edits or {}) do
    local e = ids[change.id]
    if change.omit then
      if
        change.omit ~= true
        or table_size(change) ~= 2
        or not e
        or not family[e.name]
        or (bp.wires and next(bp.wires))
        or bp.schedules
        or e.connections
        or e.neighbours
        or e.wires
        or e.items
        or e.tags
      then
        return
      end
      for i, v in ipairs(bp.entities) do
        if v == e then
          table.remove(bp.entities, i)
          break
        end
      end
      if #bp.entities == 0 then
        return
      end
      modified[change.id] = true
      ids[change.id] = nil
    elseif change.add then
      if
        change.id
        or not family[change.add]
        or #bp.entities >= 500
        or type(change.x) ~= "number"
        or type(change.y) ~= "number"
        or not turn(change.direction or 0)
      then
        return
      end
      local name = change.add
      local proto = prototypes.entity[name]
      if not proto or not p.force.recipes[name] or not p.force.recipes[name].enabled then
        return
      end
      if proto.type == "underground-belt" or proto.type == "splitter" then
        return
      end
      if (change.x - proto.tile_width / 2) % 1 ~= 0 or (change.y - proto.tile_height / 2) % 1 ~= 0 then
        return
      end
      max = max + 1
      e = {
        entity_number = max,
        name = name,
        position = { x = change.x, y = change.y },
        direction = change.direction or 0,
      }
      bp.entities[#bp.entities + 1] = e
      modified[max] = true
    end
    if not e then
      return
    end
    if change.replace and not replace(e, change.replace) then
      return
    end
    if change.recipe then
      if
        prototypes.entity[e.name].type ~= "assembling-machine"
        or not S.recipe(p.force, change.recipe, e.name)
        or (e.items and next(e.items))
      then
        return
      end
      e.recipe = change.recipe
      modified[e.entity_number] = true
    end
    if change.dx or change.dy or change.direction then
      if
        not family[e.name]
        or (bp.wires and next(bp.wires))
        or (e.wires and next(e.wires))
        or e.connections
        or e.neighbours
      then
        return
      end
      if not shift(change.dx or 0) or not shift(change.dy or 0) then
        return
      end
      if change.direction then
        if not turn(change.direction) or prototypes.entity[e.name].type == "splitter" then
          return
        end
        e.direction = change.direction
      end
      e.position.x = e.position.x + (change.dx or 0)
      e.position.y = e.position.y + (change.dy or 0)
      modified[e.entity_number] = true
    end
  end
  -- Detect overlaps before the game can silently drop an invalid edit.
  local used = {}
  for _, e in ipairs(bp.entities) do
    local proto = prototypes.entity[e.name]
    local x, y = e.position.x, e.position.y
    local w, h = proto.tile_width, proto.tile_height
    if (e.direction or 0) % 8 == 4 then
      w, h = h, w
    end
    if math.abs(x) + w / 2 > 127 or math.abs(y) + h / 2 > 127 then
      return
    end
    for i = math.floor(x - w / 2 + 0.01), math.ceil(x + w / 2 - 0.01) - 1 do
      for j = math.floor(y - h / 2 + 0.01), math.ceil(y + h / 2 - 0.01) - 1 do
        local k = i .. ":" .. j
        if used[k] and (modified[e.entity_number] or modified[used[k]]) then
          return
        end
        used[k] = e.entity_number
      end
    end
  end
  return table_size(modified)
end
local function find(p, bp, a, clear, z)
  local rx, ry = 0, 0
  for _, e in ipairs(bp.get_blueprint_entities()) do
    local proto = prototypes.entity[e.name]
    local w, h = proto.tile_width, proto.tile_height
    if (e.direction or 0) % 8 == 4 then
      w, h = h, w
    end
    rx = math.max(rx, math.abs(e.position.x) + w / 2)
    ry = math.max(ry, math.abs(e.position.y) + h / 2)
  end
  if math.max(rx, ry) > 128 or (a.rotation and not turn(a.rotation)) then
    return
  end
  local center = a.x and { x = a.x, y = a.y } or p.position
  if type(center.x) ~= "number" or type(center.y) ~= "number" or util.dist(center, p.position) > 512 then
    return
  end
  local tried = 0
  for _, r in ipairs(a.x and not a.relocate and { 0 } or { 0, 4, 8, 12, 16, 24, 32, 48, 64 }) do
    for _, v in
      ipairs(r == 0 and { { 0, 0 } } or {
        { 1, 0 },
        { 0, 1 },
        { -1, 0 },
        { 0, -1 },
        { 1, 1 },
        { -1, 1 },
        { -1, -1 },
        {
          1,
          -1,
        },
      })
    do
      local at = { x = math.floor(center.x) + r * v[1], y = math.floor(center.y) + r * v[2] }
      for _, rot in ipairs(a.rotation and { a.rotation } or { 0, 4 }) do
        local x, y = rx, ry
        if rot % 8 == 4 then
          x, y = y, x
        end
        tried = tried + 1
        if
          util.dist(at, p.position) <= 512
          and clear(p, at, x + 0.25, y + 0.25, z)
          and p.surface.count_tiles_filtered({
              area = { { at.x - x, at.y - y }, { at.x + x, at.y + y } },
              collision_mask = "water_tile",
              limit = 1,
            })
            == 0
        then
          return { x = at.x, y = at.y, rotation = rot, tried = tried }
        end
      end
    end
  end
end
function D.reset()
  drafts = {}
end
local function get(p, a, selected)
  local key = a.draft == "latest" and seq or a.draft
  local d = drafts[key]
  if
    d
    and d.owner == p.index
    and d.surface == p.surface.index
    and d.expires >= game.tick
    and export(selected(p, d.slot)) == d.source
  then
    return d
  end
end
function D.read(p, a, preview, selected, clear, zones)
  local d = a.draft and get(p, a, selected)
  if a.draft and not d then
    return { error = "draft_changed" }
  end
  local slot = d and d.slot or a.slot
  local original = d and d.source or export(selected(p, slot))
  local data = load(d and d.code or original)
  if not data then
    return { error = "blueprint" }
  end
  if not preview then
    return describe(p, data, a.offset or 0)
  end
  local previous = describe(p, data, 500).need
  local changed = revise(p, data, a)
  if not changed then
    return { error = "draft_edit" }
  end
  local code = changed == 0 and (d and d.code or original)
    or "0" .. helpers.encode_string(helpers.table_to_json(data))
  if d and not a.x then
    a.x, a.y = d.at.x, d.at.y
  end
  if d and not a.rotation then
    a.rotation = d.at.rotation
  end
  local at = temporary(code, function(bp)
    if bp.get_blueprint_entity_count() ~= #data.blueprint.entities or bp.blueprint_absolute_snapping then
      return
    end
    return find(p, bp, a, clear, zones(p))
  end)
  if not at then
    return { error = "draft_site" }
  end
  seq = seq + 1
  drafts[seq - 6] = nil
  drafts[seq] = {
    owner = p.index,
    surface = p.surface.index,
    slot = slot,
    source = original,
    code = code,
    at = at,
    expires = game.tick + 36000,
  }
  local result = describe(p, data, 0)
  result.added, result.saved = {}, {}
  for k, n in pairs(previous) do
    local delta = n - (result.need[k] or 0)
    if delta > 0 then
      result.saved[k] = delta
    end
  end
  for k, n in pairs(result.need) do
    local delta = n - (previous[k] or 0)
    if delta > 0 then
      result.added[k] = delta
    end
  end
  result.draft, result.changed, result.x, result.y, result.rotation, result.tried =
    seq, changed, at.x, at.y, at.rotation, at.tried
  return result
end
function D.apply(p, a, selected, clear, zones)
  local d = get(p, a, selected)
  if not d then
    return nil, "draft_changed"
  end
  local result = temporary(d.code, function(bp)
    local q = find(p, bp, d.at, clear, zones(p))
    if not q then
      return
    end
    local ghosts = bp.build_blueprint({
      surface = p.surface,
      force = p.force,
      position = { q.x, q.y },
      direction = q.rotation,
      build_mode = defines.build_mode.normal,
      raise_built = true,
    })
    if ghosts and #ghosts > 0 then
      return ghosts
    end
  end)
  if not result then
    return nil, "draft_site"
  end
  return result, { x = d.at.x, y = d.at.y }
end
return D
