-- Read-only map observations. Never chart, generate, teleport, change forces or run orders here.
local util = require("modules.util")
local World = { tools = {} }
local tools = World.tools
local statuses = {}
for k, n in pairs(defines.entity_status) do
  statuses[n] = k
end

local function explored(p, s)
  if s == p.surface then
    return true
  end
  for c in s.get_chunks() do
    if p.force.is_chunk_charted(s, c) then
      return true
    end
  end
  return false
end

World.explored = explored

function World.surface(p, a)
  if not a.surface then
    return p.surface
  end
  assert(type(a.surface) == "number")
  local s = game.get_surface(a.surface)
  assert(s and explored(p, s))
  return s
end

local function page(a, rows, out)
  local skip = a.offset or 0
  assert(skip >= 0 and math.floor(skip) == skip)
  out.total, out.rows = #rows, {}
  for i = skip + 1, math.min(skip + 80, #rows) do
    out.rows[#out.rows + 1] = rows[i]
  end
  if skip + 80 < #rows then
    out.next_offset = skip + 80
  end
  return out
end

local function extend(row, x, y)
  row.min_x = math.min(row.min_x or x, x)
  row.min_y = math.min(row.min_y or y, y)
  row.max_x = math.max(row.max_x or x, x)
  row.max_y = math.max(row.max_y or y, y)
end

function tools.world(p, a)
  local rows = {}
  for _, s in pairs(game.surfaces) do
    local row = { surface = s.index, name = s.name, charted = 0, visible = 0 }
    for c in s.get_chunks() do
      if p.force.is_chunk_charted(s, c) then
        row.charted = row.charted + 1
        if p.force.is_chunk_visible(s, c) then
          row.visible = row.visible + 1
        end
        extend(row, c.x * 32, c.y * 32)
        extend(row, c.x * 32 + 31, c.y * 32 + 31)
      end
    end
    if row.charted > 0 or s == p.surface then
      rows[#rows + 1] = row
    end
  end
  table.sort(rows, function(a, b)
    return a.surface < b.surface
  end)
  return page(a, rows, {})
end

local function add(t, key, n)
  t[key] = (t[key] or 0) + (n or 1)
end

-- Returns map coverage even in fog. Only live chunks can report natural resources or enemies.
local function scan(p, s, c, detail)
  local x, y = c.x * 32, c.y * 32
  local row =
    { x = x, y = y, visible = p.force.is_chunk_visible(s, c), resources = {}, enemies = {}, terrain = {} }
  if not row.visible then
    return row
  end
  local area = { { x, y }, { x + 32, y + 32 } }
  for _, e in pairs(s.find_entities_filtered({ area = area, type = "resource" })) do
    local at = e.position
    if at.x >= x and at.x < x + 32 and at.y >= y and at.y < y + 32 then
      add(row.resources, e.name, e.amount)
    end
  end
  if detail then
    for _, e in pairs(s.find_entities_filtered({ area = area, force = "enemy" })) do
      local at = e.position
      if at.x >= x and at.x < x + 32 and at.y >= y and at.y < y + 32 then
        add(row.enemies, e.name)
      end
    end
    for _, tile in pairs(s.find_tiles_filtered({ area = area })) do
      add(row.terrain, tile.name)
    end
  end
  return row
end

function tools.map_area(p, a)
  local s, rows = World.surface(p, a), {}
  local cx, cy = math.floor(a.x / 32), math.floor(a.y / 32)
  for y = cy - 2, cy + 2 do
    for x = cx - 2, cx + 2 do
      local c = { x = x, y = y }
      if p.force.is_chunk_charted(s, c) then
        rows[#rows + 1] = scan(p, s, c, true)
      end
    end
  end
  return page(a, rows, { surface = s.index })
end

function tools.map_chunks(p, a)
  local s, rows = World.surface(p, a), {}
  for c in s.get_chunks() do
    if p.force.is_chunk_charted(s, c) then
      local visible = p.force.is_chunk_visible(s, c)
      if not a.resource then
        rows[#rows + 1] = { x = c.x * 32, y = c.y * 32, visible = visible }
      elseif visible then
        local row = scan(p, s, c, false)
        if row.resources[a.resource] then
          rows[#rows + 1] = row
        end
      end
    end
  end
  table.sort(rows, function(l, r)
    if a.resource and l.resources[a.resource] ~= r.resources[a.resource] then
      return l.resources[a.resource] > r.resources[a.resource]
    end
    if l.y == r.y then
      return l.x < r.x
    end
    return l.y < r.y
  end)
  return page(a, rows, { surface = s.index })
end

local function describe(e, recipe, state)
  local row = {
    name = e.name,
    id = e.unit_number,
    type = e.type,
    x = e.position.x,
    y = e.position.y,
    direction = e.direction,
    recipe = recipe,
    status = state,
    network = e.electric_network_id,
    quality = e.quality.name,
  }
  local inv
  if e.type == "container" or e.type == "logistic-container" or e.type == "infinity-container" then
    inv = e.get_inventory(defines.inventory.chest)
  elseif e.type == "assembling-machine" or e.type == "furnace" or e.type == "rocket-silo" then
    row.products_finished = e.products_finished
    if not recipe and e.type == "furnace" and e.previous_recipe then
      row.last_recipe = e.previous_recipe.name
    end
    inv = e.get_output_inventory()
    local input = e.get_inventory(defines.inventory.crafter_input)
    if input then
      row.inputs = util.contents_to_map(input.get_contents())
    end
  elseif e.type == "transport-belt" or e.type == "underground-belt" or e.type == "splitter" then
    row.contents = {}
    for i = 1, e.get_max_transport_line_index() do
      for k, v in pairs(util.contents_to_map(e.get_transport_line(i).get_contents())) do
        add(row.contents, k, v)
      end
    end
  end
  if inv then
    row.contents = util.contents_to_map(inv.get_contents())
  end
  return row
end

-- Entity ghosts are plans, not finished buildings. Read their inner prototype,
-- never a blueprint string, map label, circuit data or custom tags.
function tools.ghost_search(p, a)
  local s = World.surface(p, a)
  local query = { type = { "entity-ghost", "tile-ghost" }, force = p.force }
  if a.x or a.y then
    query.position = { x = a.x, y = a.y }
    query.radius = math.min(1000000, math.max(1, a.radius or 64))
  end
  local skip = a.offset or 0
  assert(skip >= 0 and math.floor(skip) == skip)
  local st = storage.companion_blueprints
  local out = { surface = s.index, total = 0, tracked = 0, tiles = 0, by_name = {}, need = {}, rows = {} }
  for _, g in pairs(s.find_entities_filtered(query)) do
    local name = g.ghost_name
    local inner = g.type == "entity-ghost" and g.ghost_type
    local recipe = inner == "assembling-machine" and g.get_recipe()
    if
      (not a.name or a.name == name or a.name == g.type)
      and (not a.type or a.type == g.type)
      and (not a.status or a.status == "ghost")
      and (not a.recipe or recipe and recipe.name == a.recipe)
    then
      local tile = g.type == "tile-ghost"
      local tracked = st and st.seen[g.unit_number] or false
      out.total = out.total + 1
      if tracked then
        out.tracked = out.tracked + 1
      end
      if tile then
        out.tiles = out.tiles + 1
      end
      add(out.by_name, name)
      local part = (g.ghost_prototype.items_to_place_this or {})[1]
      local item, count = part and part.name, part and (part.count or 1)
      if item then
        out.need[item] = (out.need[item] or 0) + count
      end
      if out.total > skip and #out.rows < 80 then
        out.rows[#out.rows + 1] = {
          name = name,
          id = g.unit_number,
          item = item,
          count = count,
          recipe = recipe and recipe.name or nil,
          type = g.type,
          x = g.position.x,
          y = g.position.y,
          quality = not tile and g.quality.name or nil,
          status = "ghost",
          tracked = tracked,
          ready = g.is_registered_for_construction(),
        }
      end
    end
  end
  if out.total > skip + 80 then
    out.next_offset = skip + 80
  end
  return out
end

-- Native surface filters apply before inspection. Only read inventories for the requested page.
function tools.map_search(p, a)
  if
    a.type == "entity-ghost"
    or a.type == "tile-ghost"
    or a.name == "entity-ghost"
    or a.name == "tile-ghost"
    or a.status == "ghost"
  then
    return tools.ghost_search(p, a)
  end
  local s = World.surface(p, a)
  local query = { force = p.force, name = a.name, type = a.type }
  if a.x or a.y then
    query.position = { x = a.x, y = a.y }
    query.radius = math.min(1000000, math.max(1, a.radius or 64))
  end
  local skip = a.offset or 0
  local out = { surface = s.index, total = 0, rows = {}, by_name = {}, by_recipe = {}, by_status = {} }
  for _, e in pairs(s.find_entities_filtered(query)) do
    if
      e.type ~= "entity-ghost"
      and e.type ~= "tile-ghost"
      and (e.prototype.is_building or e.prototype.items_to_place_this)
    then
      local recipe
      if e.type == "assembling-machine" or e.type == "furnace" or e.type == "rocket-silo" then
        local r = e.get_recipe()
        recipe = r and r.name
      end
      local state = statuses[e.status] or "other"
      if (not a.recipe or recipe == a.recipe) and (not a.status or state == a.status) then
        out.total = out.total + 1
        add(out.by_name, e.name)
        add(out.by_status, state)
        if recipe then
          add(out.by_recipe, recipe)
        end
        if out.total > skip and #out.rows < 80 then
          out.rows[#out.rows + 1] = describe(e, recipe, state)
        end
      end
    end
  end
  if out.total > skip + 80 then
    out.next_offset = skip + 80
  end
  return out
end

-- Electric statistics are joules per tick. Other production graphs report rates per minute.
local function electricity(p, s, a, precision)
  local rows, seen = {}, {}
  local function network(id, stats, at)
    if not id or not stats or seen[id] then
      return
    end
    seen[id] = true
    local used, made = 0, 0
    for name in pairs(stats.input_counts) do
      used = used + util.flow_count(stats, name, "input", precision)
    end
    for name in pairs(stats.output_counts) do
      made = made + util.flow_count(stats, name, "output", precision)
    end
    rows[#rows + 1] =
      { network = id, x = at and at.x, y = at and at.y, production_w = made * 60, consumption_w = used * 60 }
  end
  if s.has_global_electric_network then
    network(0, s.global_electric_network_statistics)
  end
  for _, e in pairs(s.find_entities_filtered({ type = "electric-pole", force = p.force })) do
    if not seen[e.electric_network_id] then
      network(e.electric_network_id, e.electric_network_statistics, e.position)
    end
  end
  table.sort(rows, function(l, r)
    return l.network < r.network
  end)
  return page(a, rows, { surface = s.index })
end

function tools.statistics(p, a)
  local s = World.surface(p, a)
  local group = a.group or "items"
  local precision = assert(defines.flow_precision_index[a.period or "one_minute"])
  if group == "electricity" then
    return electricity(p, s, a, precision)
  end
  local stats
  if group == "items" then
    stats = p.force.get_item_production_statistics(s)
  elseif group == "fluids" then
    stats = p.force.get_fluid_production_statistics(s)
  elseif group == "buildings" then
    stats = p.force.get_entity_build_count_statistics(s)
  elseif group == "kills" then
    stats = p.force.get_kill_count_statistics(s)
  else
    error("Invalid statistics group")
  end
  local made, used, names = stats.input_counts, stats.output_counts, {}
  if a.items then
    for _, name in ipairs(a.items) do
      names[name] = true
    end
  else
    for name in pairs(made) do
      names[name] = true
    end
    for name in pairs(used) do
      names[name] = true
    end
  end
  local rows = {}
  for _, name in ipairs(util.sorted_keys(names)) do
    rows[#rows + 1] = {
      name = name,
      input_total = made[name] or 0,
      output_total = used[name] or 0,
      input_per_min = util.flow_count(stats, name, "input", precision),
      output_per_min = util.flow_count(stats, name, "output", precision),
    }
  end
  return page(a, rows, { surface = s.index })
end

return World
