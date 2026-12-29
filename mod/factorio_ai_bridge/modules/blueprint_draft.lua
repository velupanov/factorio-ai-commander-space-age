-- Only a filtered, numbered inventory of a blueprint leaves the game. Keep
-- unrecognized settings, tags and encoded data stay local to the session.
local C = require("modules.circuit_logic")
local util = require("modules.util")
local Recipes = require("modules.machine_recipes")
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
  local code = bp.object_name == "LuaRecord" and bp.export_record() or bp.export_stack()
  return code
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
  if not proto or not family[name] or family[name] ~= family[e.name] or not item then
    return false
  end
  if proto.tile_width ~= prev.tile_width or proto.tile_height ~= prev.tile_height then
    return false
  end
  if e.items and next(e.items) or (e.quality or "normal") ~= "normal" then
    return false
  end
  if e.recipe and Recipes.check(p.force, e.recipe, name) then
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
local function describe(p, data, a)
  local offset, skip = a.offset or 0, a.wire_offset or 0
  local report = { total = #data.blueprint.entities, need = {}, rows = {}, locked = {}, by_name = {} }
  local links, arms, belts = endpoints(data.blueprint)
  report.open_arms, report.open_belts = arms, belts
  local endpoints_by_id = {}
  report.wires, report.circuit_count, report.wire_count, report.matched = {}, 0, 0, 0
  local wire_matches = 0
  for _, w in ipairs(data.blueprint.wires or {}) do
    local edge = C.edge(w[1], w[2], w[3], w[4])
    if edge then
      report.wire_count = report.wire_count + 1
      endpoints_by_id[w[1]], endpoints_by_id[w[3]] = true, true
      if not a.id or w[1] == a.id or w[3] == a.id then
        wire_matches = wire_matches + 1
        if wire_matches > skip and #report.wires < 96 then
          report.wires[#report.wires + 1] = edge
        end
      end
    end
  end
  if wire_matches > skip + 96 then
    report.next_wire_offset = skip + 96
  end
  for _, e in ipairs(data.blueprint.entities) do
    local item, n = util.item_to_place(e.name)
    if item then
      report.need[item] = (report.need[item] or 0) + n
      if p.force.recipes[item] and not p.force.recipes[item].enabled then
        report.locked[item] = true
      end
    end
    report.by_name[e.name] = (report.by_name[e.name] or 0) + 1
    local wired = endpoints_by_id[e.entity_number] or e.control_behavior or C.component(e.name)
    if wired then
      report.circuit_count = report.circuit_count + 1
    end
    local match = (not a.id or e.entity_number == a.id)
      and (not a.name or e.name == a.name)
      and (not a.circuit_only or wired)
    if match then
      report.matched = report.matched + 1
    end
    if match and report.matched > offset and #report.rows < 64 then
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
        quality = e.quality,
        choices = choices,
        logic = C.describe(e.name, e.control_behavior),
        reach = prototypes.entity[e.name].get_max_circuit_wire_distance(e.quality or "normal"),
      }
    end
  end
  if offset + 64 < report.matched then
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
-- Resolve actual prototypes (including expansions and installed mods).
local function editable(name)
  local proto = prototypes.entity[name]
  return proto and util.item_to_place(name) and not proto.has_flag("not-blueprintable")
end
function D.parts(p, a)
  local out = { rows = {}, total = 0 }
  local names = {}
  for name in pairs(prototypes.entity) do
    if (not a.query or name:find(a.query, 1, true)) and editable(name) then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  out.total = #names
  local start = a.offset or 0
  for i = start + 1, math.min(start + 64, #names) do
    local name = names[i]
    local proto = prototypes.entity[name]
    local item, count = util.item_to_place(name)
    local recipe = p.force.recipes[item]
    out.rows[#out.rows + 1] = {
      name = name,
      item = item,
      count = count,
      width = proto.tile_width,
      height = proto.tile_height,
      locked = recipe and not recipe.enabled or false,
      direct = name ~= "space-platform-hub",
      ghost = proto.type ~= "construction-robot"
        and proto.type ~= "logistic-robot"
        and proto.type ~= "plant"
        and name ~= "space-platform-hub",
      reach = proto.get_max_circuit_wire_distance("normal"),
    }
  end
  if start + 64 < #names then
    out.next_offset = start + 64
  end
  return out
end
local function size(name, dir)
  local proto = prototypes.entity[name]
  if dir % 8 == 4 then
    return proto.tile_height, proto.tile_width
  end
  return proto.tile_width, proto.tile_height
end
local function rewire(bp, ids, refs, changes, modified)
  if type(changes) ~= "table" then
    return nil, "circuit_wire"
  end
  local edges, removed, added = {}, {}, {}
  for _, w in ipairs(bp.wires or {}) do
    edges[C.key(w[1], w[2], w[3], w[4])] = w
  end
  for _, v in ipairs(changes) do
    local a, b = ids[refs[v.from] or v.from], ids[refs[v.to] or v.to]
    if not a or not b then
      return nil, "circuit_wire"
    end
    local i, j = C.port(a.name, v.color, v.source, true), C.port(b.name, v.color, v.target, false)
    if not i or not j or (a == b and i == j) then
      return nil, "circuit_wire"
    end
    local key = C.key(a.entity_number, i, b.entity_number, j)
    if v.remove then
      if not edges[key] or removed[key] then
        return nil, "circuit_wire"
      end
      removed[key] = true
    else
      if edges[key] then
        return nil, "circuit_wire"
      end
      local w = { a.entity_number, i, b.entity_number, j }
      edges[key] = w
      added[#added + 1] = w
    end
    modified[a.entity_number], modified[b.entity_number] = true, true
  end
  local keep = {}
  local function accept(w)
    local x, i, y, j = w[1], w[2], w[3], w[4]
    if removed[C.key(x, i, y, j)] then
      return true
    end
    if modified[x] or modified[y] then
      local a, b = ids[x], ids[y]
      if not a or not b or a.omitted or b.omitted then
        return false
      end
      local function range(e, k)
        local proto = prototypes.entity[e.name]
        if k > 4 then
          return proto.get_max_wire_distance(e.quality or "normal")
        end
        return proto.get_max_circuit_wire_distance(e.quality or "normal")
      end
      local r = math.min(range(a, i) or 0, range(b, j) or 0)
      if r <= 0 or util.dist(a.position, b.position) > r then
        return false
      end
    end
    keep[#keep + 1] = w
    return true
  end
  for _, list in ipairs({ bp.wires or {}, added }) do
    for _, w in ipairs(list) do
      if not accept(w) then
        return nil, "circuit_reach"
      end
    end
  end
  bp.wires = #keep > 0 and keep or nil
  return { wires_added = #added, wires_removed = table_size(removed) }
end
local function revise(p, data, a)
  local refs = {}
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
  if type(a.edits or {}) ~= "table" then
    return
  end
  for _, change in ipairs(a.edits or {}) do
    local e = ids[change.id]
    if change.omit then
      if
        change.omit ~= true
        or table_size(change) ~= 2
        or not e
        or not editable(e.name)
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
      e.omitted = true
    elseif change.add then
      if not editable(change.add) then
        return nil, "direct_part"
      end
      if
        change.id
        or type(change.x) ~= "number"
        or type(change.y) ~= "number"
        or not turn(change.direction or 0)
      then
        return
      end
      if change.quality and not prototypes.quality[change.quality] then
        return nil, "quality_unknown"
      end
      local name = change.add
      local proto = prototypes.entity[name]
      if not proto then
        return
      end
      if name == "space-platform-hub" then
        return nil, "platform_hub"
      end
      if
        a.op ~= "direct"
        and (proto.type == "construction-robot" or proto.type == "logistic-robot" or proto.type == "plant")
      then
        return nil, "no_ghost_type"
      end
      local w, h = size(name, change.direction or 0)
      if
        (change.x - w / 2) % 1 ~= 0
        or (change.y - h / 2) % 1 ~= 0
        or math.abs(change.x) >= 1000000
        or math.abs(change.y) >= 1000000
      then
        return nil, "draft_grid"
      end
      max = max + 1
      e = {
        entity_number = max,
        name = name,
        position = { x = change.x, y = change.y },
        quality = change.quality,
        direction = change.direction or 0,
      }
      bp.entities[#bp.entities + 1] = e
      ids[max] = e
      if change.key then
        if type(change.key) ~= "string" or refs[change.key] then
          return
        end
        refs[change.key] = max
      end
      if proto.type == "underground-belt" then
        e.type = change.belt_end or "input"
        if e.type ~= "input" and e.type ~= "output" then
          return
        end
      elseif change.belt_end then
        return
      end
      modified[max] = true
    end
    if not e or e.omitted and not change.omit then
      return
    end
    if change.logic then
      local previous = C.describe(e.name, e.control_behavior)
      if previous and (previous.managed or previous.truncated) then
        return nil, "circuit_logic"
      end
      local cb = C.compile(e.name, change.logic)
      if not cb then
        return nil, "circuit_logic"
      end
      if C.kind(e.name) == "gate" then
        e.control_behavior = e.control_behavior or {}
        for k, v in pairs(cb) do
          e.control_behavior[k] = v
        end
      else
        e.control_behavior = cb
      end
      modified[e.entity_number] = true
    end
    if change.replace and not replace(e, change.replace) then
      return
    end
    if change.recipe then
      local why = Recipes.check(p.force, change.recipe, e.name)
      if why then
        return nil, why
      end
      if e.items and next(e.items) then
        return nil, "recipe_stock"
      end
      e.recipe = change.recipe
      modified[e.entity_number] = true
    end
    if change.dx or change.dy or change.direction then
      if not editable(e.name) or (e.wires and next(e.wires)) or e.connections or e.neighbours then
        return
      end
      if not shift(change.dx or 0) or not shift(change.dy or 0) then
        return
      end
      if change.direction then
        if not turn(change.direction) or (not change.add and prototypes.entity[e.name].type == "splitter") then
          return
        end
        local w, h = size(e.name, e.direction or 0)
        local nw, nh = size(e.name, change.direction)
        e.position.x = e.position.x + (nw - w) / 2
        e.position.y = e.position.y + (nh - h) / 2
        e.direction = change.direction
      end
      e.position.x = e.position.x + (change.dx or 0)
      e.position.y = e.position.y + (change.dy or 0)
      modified[e.entity_number] = true
    end
  end
  if #bp.entities == 0 then
    return
  end
  local delta, why = rewire(bp, ids, refs, a.wires or {}, modified)
  if not delta then
    return nil, why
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
  return table_size(modified), delta
end
local function find(p, bp, a, clear, z)
  local rx, ry = 0, 0
  if bp.get_blueprint_tiles then
    for _, v in pairs(bp.get_blueprint_tiles() or {}) do
      rx = math.max(rx, math.abs(v.position.x) + 1)
      ry = math.max(ry, math.abs(v.position.y) + 1)
    end
  end
  for _, e in ipairs(bp.get_blueprint_entities() or {}) do
    local proto = prototypes.entity[e.name]
    local w, h = proto.tile_width, proto.tile_height
    if (e.direction or 0) % 8 == 4 then
      w, h = h, w
    end
    rx = math.max(rx, math.abs(e.position.x) + w / 2)
    ry = math.max(ry, math.abs(e.position.y) + h / 2)
  end
  if a.rotation and not turn(a.rotation) then
    return
  end
  local center = a.x and { x = a.x, y = a.y } or p.position
  if
    type(center.x) ~= "number"
    or type(center.y) ~= "number"
    or math.abs(center.x) >= 1000000
    or math.abs(center.y) >= 1000000
  then
    return
  end
  local tried = 0
  local avoid_characters = not a.x or a.relocate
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
          math.abs(at.x) + x < 1000000
          and math.abs(at.y) + y < 1000000
          and clear(p, at, x + 0.25, y + 0.25, z)
          and (not avoid_characters or p.surface.count_entities_filtered({
            area = { { at.x - x, at.y - y }, { at.x + x, at.y + y } },
            type = "character",
            limit = 1,
          }) == 0)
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
-- Factorio can renumber entities while importing, compare the actual
-- endpoints including the connector ID at each position.
local function edge_set(bp)
  local ids, edges = {}, {}
  for _, e in ipairs(bp.entities) do
    ids[e.entity_number] = e.name .. "@" .. e.position.x .. "," .. e.position.y
  end
  for _, w in ipairs(bp.wires or {}) do
    local x, y = ids[w[1]] .. "/" .. w[2], ids[w[3]] .. "/" .. w[4]
    edges[#edges + 1] = x < y and x .. "|" .. y or y .. "|" .. x
  end
  table.sort(edges)
  return table.concat(edges, ";")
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
    and (d.blank or export(selected(p, d.slot)) == d.source)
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
  if a.blank and (a.slot or a.draft or not preview) then
    return { error = "draft_edit" }
  end
  local blank = a.blank or d and d.blank
  local original = not blank and (d and d.source or export(selected(p, slot)))
  local data = load(d and d.code or original)
  if a.blank then
    local major, minor = script.active_mods.base:match("^(%d+)%.(%d+)")
    data = { blueprint = { entities = {}, item = "blueprint", version = (major * 65536 + minor) * 4294967296 } }
  end
  if not data then
    return { error = "blueprint" }
  end
  if not preview then
    local info = describe(p, data, a)
    info.custom = blank or false
    info.site_required = d and d.at.site_required
    return info
  end
  local previous = {}
  for _, e in ipairs(data.blueprint.entities) do
    local item, n = util.item_to_place(e.name)
    if item then
      previous[item] = (previous[item] or 0) + n
    end
  end
  local changed, delta = revise(p, data, a)
  if not changed then
    return { error = delta or "draft_edit" }
  end
  local code = changed == 0 and (d and d.code or original)
    or "0" .. helpers.encode_string(helpers.table_to_json(data))
  if d and not a.x then
    a.x, a.y = d.at.x, d.at.y
  end
  if d and not a.rotation then
    a.rotation = d.at.rotation
  end
  local reason
  local at = temporary(code, function(bp)
    if bp.get_blueprint_entity_count() ~= #data.blueprint.entities or bp.blueprint_absolute_snapping then
      return
    end
    local roundtrip = load(export(bp))
    if not roundtrip or edge_set(roundtrip.blueprint) ~= edge_set(data.blueprint) then
      return
    end
    local function settings(b)
      local rows = {}
      for _, e in ipairs(b.entities) do
        if e.recipe then
          rows[#rows + 1] = e.name .. "@" .. e.position.x .. "," .. e.position.y .. "=" .. e.recipe
        end
      end
      table.sort(rows)
      return table.concat(rows, ";")
    end
    if settings(roundtrip.blueprint) ~= settings(data.blueprint) then
      reason = "recipe_rejected"
      return
    end
    local result = find(p, bp, a, clear, zones(p))
    if not result and blank and not a.x then
      return { site_required = true, rotation = a.rotation or 0 }
    end
    return result
  end)
  if not at then
    return { error = reason or "draft_site" }
  end
  seq = seq + 1
  drafts[seq - 6] = nil
  drafts[seq] = {
    owner = p.index,
    surface = p.surface.index,
    slot = slot,
    source = original,
    blank = blank,
    code = code,
    at = at,
    expires = game.tick + 36000,
  }
  local result = describe(p, data, {})
  result.custom = blank or false
  result.site_required = at.site_required
  for k, v in pairs(delta) do
    result[k] = v
  end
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
function D.save(p, a, selected)
  local d = get(p, a, selected)
  if not d then
    return { error = "draft_changed" }
  end
  local cursor = p.cursor_stack
  if not cursor or cursor.valid_for_read or p.cursor_ghost or p.cursor_record then
    return { error = "cursor_busy" }
  end
  local ok = temporary(d.code, function(bp)
    return cursor.set_stack(bp)
  end)
  if not ok then
    return { error = "draft_edit" }
  end
  return { started = true, copied = true }, "Reusable blueprint copied to your cursor."
end
function D.project(p, a, selected, clear, zones)
  if not a.draft then
    -- Physical plan: no item stack, import, native blueprint or ghost at any step.
    local bp = { entities = {} }
    local n, why = revise(p, { blueprint = bp }, a)
    if not n then
      return nil, why or "draft_edit"
    end
    local center = a.x and { x = a.x, y = a.y } or p.position
    if
      type(center.x) ~= "number"
      or type(center.y) ~= "number"
      or math.abs(center.x) >= 1000000
      or math.abs(center.y) >= 1000000
      or not turn(a.rotation or 0)
    then
      return nil, "range"
    end
    if a.x and not a.relocate then
      return bp, { x = math.floor(a.x), y = math.floor(a.y), rotation = a.rotation or 0 }
    end
    local at = find(p, {
      get_blueprint_entities = function()
        return bp.entities
      end,
    }, a, clear, zones(p))
    if not at then
      return nil, "draft_site"
    end
    return bp, at
  end
  local d = get(p, a, selected)
  if not d then
    return nil, "draft_changed"
  end
  if not d.blank then
    return nil, "custom_only"
  end
  if d.at.site_required then
    return nil, "draft_site"
  end
  return load(d.code).blueprint, d.at
end
function D.apply(p, a, selected, clear, zones)
  local d = get(p, a, selected)
  if not d then
    return nil, "draft_changed"
  end
  if d.at.site_required then
    return nil, "draft_site"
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
