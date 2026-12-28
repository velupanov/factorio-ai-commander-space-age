-- Tile coordinates are integers here. Entity specifications use tile centres.
-- Each search is bounded to one local factory and runs only on a line proposal.
local S = require("modules.materials")
local Scanner = require("modules.scanner")
local R = {}
local floor, abs, min, max = math.floor, math.abs, math.min, math.max
local directions = { { 0, -1, 0 }, { 1, 0, 4 }, { 0, 1, 8 }, { -1, 0, 12 } }
local function key(x, y)
  return x * 512 + y
end -- search width is always below 512
local function dist2(x, y, u, v)
  return (x - u) ^ 2 + (y - v) ^ 2
end
local function forbidden(g, x, y)
  for _, area in ipairs(g.zones) do
    local b = area.box
    if x >= b[1] and x < b[3] and y >= b[2] and y < b[4] then
      return true
    end
  end
  return false
end

local function powered(e)
  if not (e and e.valid and e.electric_network_id) then
    return false
  end
  local sub = e.electric_network
  local net = sub and sub.valid and sub.parent_network
  local flow = net and net.valid and net.flow_last_tick
  return flow
    and (
      flow.maximum_production > 0
      or flow.tertiary_output > 0
      or flow.accumulator_energy > 0
      or flow.total_transfer > 0
    )
end
R.powered = powered

-- Never extend an existing belt, feed its other lane, occupy a pickup/drop
-- point, or treat a pre-existing ghost as part of this job.
local function reserve(g, e)
  local ty = e.type
  local function block(x, y)
    g.blocked[key(floor(x), floor(y))] = true
  end
  if ty == "inserter" then
    block(e.pickup_position.x, e.pickup_position.y)
    block(e.drop_position.x, e.drop_position.y)
  elseif ty == "transport-belt" or ty == "underground-belt" or ty == "splitter" then
    local d = directions[1 + e.direction / 4]
    if d then
      local x, y = e.position.x + d[1], e.position.y + d[2]
      if ty == "splitter" then
        block(x + d[2] * 0.5, y + d[1] * 0.5)
        block(x - d[2] * 0.5, y - d[1] * 0.5)
      else
        block(x, y)
      end
    end
  elseif ty == "mining-drill" and e.drop_position then
    block(e.drop_position.x, e.drop_position.y)
  end
end

-- Inspect real stock. A machine may be empty between crafts, so also accept
-- the currently running recipe. The source inserter always has an exact filter.
local function scan_source(g, e)
  if e == g.ignore then
    return
  end
  local found = {}
  local function read(inv)
    if not inv then
      return
    end
    for _, stack in pairs(inv.get_contents()) do
      if stack.quality == "normal" or not stack.quality then
        found[stack.name] = true
      end
    end
  end
  local ty = e.type
  if ty == "transport-belt" then
    read(e.get_transport_line(1))
    read(e.get_transport_line(2))
  elseif ty == "container" or ty == "logistic-container" then
    read(S.chest(e))
  elseif ty == "assembling-machine" or ty == "furnace" then
    read(e.get_output_inventory())
    if e.is_crafting() then
      local r = e.get_recipe()
      if r then
        for _, product in pairs(r.products) do
          if product.type == "item" then
            found[product.name] = true
          end
        end
      end
    end
  end
  for item in pairs(found) do
    if g.wanted[item] then
      local bucket = g.sources[item] or {}
      g.sources[item] = bucket
      bucket[#bucket + 1] = e
    end
  end
end

function R.scan(p, center, wanted, ignore)
  local g = {
    x = floor(center.x),
    y = floor(center.y),
    surface = p.surface,
    force = p.force,
    wanted = wanted,
    ignore = ignore,
    blocked = {},
    sources = {},
    ports = {},
    poles = {},
    grids = {},
    budget = 30000,
    zones = Scanner.read_map_tags({ surface = p.surface.name }).no_ai,
  }
  if ignore and forbidden(g, ignore.position.x, ignore.position.y) then
    return nil, "route"
  end
  local area = { { g.x - 74, g.y - 74 }, { g.x + 75, g.y + 75 } }
  local all = p.surface.find_entities_filtered({
    area = area,
    force = p.force,
    type = {
      "container",
      "logistic-container",
      "assembling-machine",
      "furnace",
      "transport-belt",
      "electric-pole",
      "inserter",
      "underground-belt",
      "splitter",
      "mining-drill",
      "entity-ghost",
    },
    limit = 10001,
  })
  if #all > 10000 then
    return nil, "dense"
  end
  for _, e in ipairs(all) do
    local pos = e.position
    if e.type == "electric-pole" then
      local pole = {
        entity = e,
        x = pos.x,
        y = pos.y,
        id = e.electric_network_id,
        reach = e.prototype.get_max_wire_distance(e.quality),
        supply = e.prototype.get_supply_area_distance(e.quality),
      }
      g.poles[#g.poles + 1] = pole
      if powered(e) and not forbidden(g, pos.x, pos.y) and dist2(pos.x, pos.y, center.x, center.y) <= 64 ^ 2 then
        g.grids[#g.grids + 1] = pole
      end
    elseif e.type == "entity-ghost" then
      local box = e.bounding_box
      for x = floor(box.left_top.x), floor(box.right_bottom.x - 0.01) do
        for y = floor(box.left_top.y), floor(box.right_bottom.y - 0.01) do
          g.blocked[key(x, y)] = true
        end
      end
    else
      reserve(g, e)
      if dist2(pos.x, pos.y, center.x, center.y) <= 48 ^ 2 and not forbidden(g, pos.x, pos.y) then
        scan_source(g, e)
      end
    end
  end
  return g
end

local function free(g, x, y)
  if abs(g.x - x) > 63 or abs(g.y - y) > 63 then
    return false
  end
  local k = key(x, y)
  if g.blocked[k] == nil then
    g.blocked[k] = forbidden(g, x + 0.5, y + 0.5)
      or not g.surface.can_place_entity({
        name = "transport-belt",
        position = { x + 0.5, y + 0.5 },
        force = g.force,
        build_check_type = defines.build_check_type.manual,
      })
  end
  return not g.blocked[k]
end

local function clear(t, x, y)
  return not t.used[key(x, y)] and free(t.g, x, y)
end

R.clear = clear
function R.station(p, o)
  local g = R.scan(p, o.center, {})
  if not g then
    return
  end
  -- An idle parts machine from an earlier approved project can be reused.
  -- Leave it alone if the player has repurposed or connected it.
  local old = storage.companion_workshop
  if
    old
    and old.valid
    and old.force == p.force
    and old.surface == p.surface
    and old.active
    and powered(old)
    and not old.get_recipe()
    and old.get_inventory(defines.inventory.crafter_input).is_empty()
    and old.get_output_inventory().is_empty()
    and not forbidden(g, old.position.x, old.position.y)
    and dist2(old.position.x, old.position.y, g.x, g.y) <= 48 ^ 2
    and p.surface.count_entities_filtered({
        position = old.position,
        radius = 4,
        type = "inserter",
        force = p.force,
        limit = 1,
      })
      == 0
  then
    return { n = old.name, x = old.position.x, y = old.position.y }, old
  end
  -- Reserve the whole proposed layout and the belt exits while finding a
  -- free powered spot for a dedicated, engineer-owned assembly machine.
  for _, e in ipairs(o.build.entities) do
    local ix, iy = floor(e.x), floor(e.y)
    for dx = -1, 1 do
      for dy = -1, 1 do
        g.blocked[key(ix + dx, iy + dy)] = true
      end
    end
  end
  table.sort(g.grids, function(a, b)
    return dist2(a.x, a.y, g.x, g.y) < dist2(b.x, b.y, g.x, g.y)
  end)
  local checked = 0
  for _, pole in ipairs(g.grids) do
    for ring = 2, min(6, floor(pole.supply + 0.5)) do
      for dx = -ring, ring do
        for dy = -ring, ring do
          if max(abs(dx), abs(dy)) == ring then
            local x, y = floor(pole.x) + dx, floor(pole.y) + dy
            local ok = dist2(x, y, g.x, g.y) <= 48 ^ 2
            if ok then
              for i = -1, 1 do
                for j = -1, 1 do
                  if not free(g, x + i, y + j) then
                    ok = false
                  end
                end
              end
            end
            if
              ok
              and g.surface.can_place_entity({
                name = "assembling-machine-1",
                position = { x + 0.5, y + 0.5 },
                force = p.force,
              })
            then
              return { n = "assembling-machine-1", x = x + 0.5, y = y + 0.5, d = 0, m = 0 }
            end
            checked = checked + 1
            if checked >= 1800 then
              return
            end
          end
        end
      end
    end
  end
end

function R.start(g, x, y, network)
  local best, score
  for _, pole in ipairs(g.grids) do
    local d = dist2(pole.x, pole.y, x, y)
    if (not network or pole.id == network) and (not score or d < score) then
      score, best = d, pole
    end
  end
  if not best then
    return
  end
  return {
    g = g,
    net = best.id,
    used = {},
    entities = {},
    poles = {},
    inputs = {},
    plan = {
      grid = best.entity,
      taps = {},
      reserve = {},
      machines = {},
      outputs = {},
      links = {},
      intermediates = {},
    },
  }
end

-- A clearance exception is only used for the narrow approved connection to
-- existing infrastructure. The production bank keeps the user's build margin.
function R.put(t, name, x, y, d, opts)
  opts = opts or {}
  local size = opts.size or 1
  for dx = 0, size - 1 do
    for dy = 0, size - 1 do
      if not clear(t, x + dx, y + dy) then
        return false
      end
      t.used[key(x + dx, y + dy)] = true
    end
  end
  local e = {
    n = name,
    x = x + size / 2,
    y = y + size / 2,
    d = d or 0,
    r = opts.recipe,
    f = opts.filter,
    q = opts.filter and "normal" or nil,
    qc = opts.filter and "=" or nil,
    m = opts.link and 0 or nil,
  }
  t.entities[#t.entities + 1] = e
  if name == "small-electric-pole" then
    t.poles[#t.poles + 1] = e
  end
  return e
end

-- A separate vertical bus serves all rows of one ingredient. Reserve the exit
-- so the final tile cannot turn into a side load when another feed is routed.
-- Split a share into a short dead end for each upstream machine. Sending
-- one unbroken slow belt past several fast machines can starve the last row.
local function split(t, x, y, sign, outer)
  local side = x + outer
  if not clear(t, x, y) or not clear(t, side, y) then
    return false
  end
  t.used[key(x, y)], t.used[key(side, y)] = true, true
  t.entities[#t.entities + 1] = { n = "splitter", x = x + 0.5 + outer / 2, y = y + 0.5, d = sign == 1 and 8 or 0 }
  return true
end

function R.lane(t, item, x, first, last, sign, amount, outer)
  local y = sign == 1 and first or last
  local tail = sign == 1 and last or first
  local d = sign == 1 and 8 or 0
  if not clear(t, x, tail + sign) then
    return
  end
  t.used[key(x, tail + sign)] = true
  local head = y - sign
  if outer and first ~= last then
    head = y - 2 * sign
    if not R.put(t, "transport-belt", x, head, d) then
      return
    end
    for at = y, tail - sign, sign * 6 do
      if not split(t, x, at - sign, sign, outer) or not R.put(t, "transport-belt", x, at, d) then
        return
      end
      if not clear(t, x, at + sign) then
        return
      end
      t.used[key(x, at + sign)] = true
      for j = 0, 2 do
        if not R.put(t, "transport-belt", x + outer, at + sign * j, j == 2 and (outer == 1 and 12 or 4) or d) then
          return
        end
      end
      for j = 2, 4 do
        if not R.put(t, "transport-belt", x, at + sign * j, d) then
          return
        end
      end
    end
    if not R.put(t, "transport-belt", x, tail - sign, d) or not R.put(t, "transport-belt", x, tail, d) then
      return
    end
  else
    for at = head, tail, sign do
      if not R.put(t, "transport-belt", x, at, d) then
        return
      end
    end
  end
  return { item = item, x = x, y = head, amount = amount, sign = sign }
end

-- Generate all side taps, including different edges of multi-tile furnaces.
local function ports(g, item)
  if g.ports[item] then
    return g.ports[item]
  end
  local out = { count = 0 }
  g.ports[item] = out
  for _, e in ipairs(g.sources[item] or {}) do
    local b = e.bounding_box
    local x0, y0 = floor(b.left_top.x), floor(b.left_top.y)
    local x1, y1 = floor(b.right_bottom.x - 0.01), floor(b.right_bottom.y - 0.01)
    local function add(x, y, d)
      local ix, iy = x + d[1], y + d[2]
      local bx, by = ix + d[1], iy + d[2]
      if free(g, ix, iy) and free(g, bx, by) then
        local k = key(bx, by)
        local bucket = out[k] or {}
        bucket[#bucket + 1] = { entity = e, item = item, x = ix, y = iy, d = (d[3] + 8) % 16, px = x, py = y }
        out[k] = bucket
        out.count = out.count + 1
      end
    end
    for x = x0, x1 do
      add(x, y0, directions[1])
      add(x, y1, directions[3])
    end
    for y = y0, y1 do
      add(x1, y, directions[2])
      add(x0, y, directions[4])
    end
  end
  return out
end

function R.enough(e, item, amount)
  if e.type == "container" or e.type == "logistic-container" then
    return S.amount(S.chest(e), item) >= amount
  end
  return true
end
local function place_path(t, node, port, amount)
  local prev = t.plan.reserve[port.entity.unit_number]
  if not R.enough(port.entity, port.item, amount + (prev and prev[port.item] or 0)) then
    return false
  end
  local step = node
  while step do
    if step.x == port.x and step.y == port.y then
      return false
    end
    step = step.next
  end
  -- Append the extraction arm after the belts and defer it until the rest
  -- of the physical build has succeeded.
  step = node
  while step.next do
    if not R.put(t, "transport-belt", step.x, step.y, step.dir, { link = true }) then
      return false
    end
    step = step.next
  end
  local arm = R.put(t, "inserter", port.x, port.y, port.d, { link = true, filter = port.item })
  if not arm then
    return false
  end
  local taps = t.plan.taps
  taps[#taps + 1] = {
    entity = port.entity,
    direction = port.entity.direction,
    item = port.item,
    x = arm.x,
    y = arm.y,
    index = #t.entities,
    amount = amount,
  }
  local unit = port.entity.unit_number
  local saved = t.plan.reserve[unit] or {}
  saved[port.item] = (saved[port.item] or 0) + amount
  t.plan.reserve[unit] = saved
  return true
end

-- Breadth-first search backwards from a fixed input to any legal extraction
-- point. Never replace, rotate, split or pick up the player's belts.
local function route(t, input)
  local g = t.g
  local choices = ports(g, input.item)
  if choices.count == 0 then
    return false
  end
  local q, seen = { { x = input.x, y = input.y } }, {}
  local head = 1
  while head <= #q and head <= 5500 and g.budget > 0 do
    local node = q[head]
    head = head + 1
    g.budget = g.budget - 1
    for _, port in ipairs(choices[key(node.x, node.y)] or {}) do
      if clear(t, port.x, port.y) and place_path(t, node, port, input.amount) then
        return true
      end
    end
    for _, d in ipairs(directions) do
      local x, y = node.x + d[1], node.y + d[2]
      local k = key(x, y)
      if not seen[k] and clear(t, x, y) then
        seen[k] = true
        q[#q + 1] = { x = x, y = y, next = node, dir = (d[3] + 8) % 16 }
      end
    end
  end
  return false
end

function R.belts(t, reverse)
  -- Run the most constrained connection first. Try the other order if an
  -- earlier path cut off the only route to a later input.
  for i, input in ipairs(t.inputs) do
    input.rank = ports(t.g, input.item).count
    input.index = i
  end
  table.sort(t.inputs, function(a, b)
    if a.rank == b.rank then
      return a.index < b.index
    end
    return a.rank < b.rank
  end)
  for j = 1, #t.inputs do
    local i = reverse and #t.inputs + 1 - j or j
    if not route(t, t.inputs[i]) then
      return false
    end
  end
  return true
end

local function pole_allowed(t, x, y)
  -- New small poles must never bridge two pre-existing networks.
  local reach = prototypes.entity["small-electric-pole"].get_max_wire_distance()
  for _, p in ipairs(t.g.poles) do
    if p.id ~= t.net and dist2(p.x, p.y, x, y) <= min(reach, p.reach) ^ 2 then
      return false
    end
  end
  return true
end

local function covers(p, x, y)
  local d = p.supply or 2.5
  return abs(p.x - x) < d + 0.49 and abs(p.y - y) < d + 0.49
end
local function cover_arm(t, arm)
  for _, p in ipairs(t.poles) do
    if covers(p, arm.x, arm.y) then
      return true
    end
  end
  for _, p in ipairs(t.g.grids) do
    if p.id == t.net and covers(p, arm.x, arm.y) then
      return true
    end
  end
  for r = 1, 2 do
    for dx = -r, r do
      for dy = -r, r do
        local x, y = floor(arm.x) + dx, floor(arm.y) + dy
        if max(abs(dx), abs(dy)) == r and clear(t, x, y) and pole_allowed(t, x + 0.5, y + 0.5) then
          return R.put(t, "small-electric-pole", x, y, nil, { link = true })
        end
      end
    end
  end
end

-- Grow a short tree of poles from one powered network. The normal game
-- auto-wiring does the actual work. Every proposed span fits both prototypes.
function R.power(t)
  for _, point in ipairs(t.power_points or {}) do
    if not cover_arm(t, point) then
      return false
    end
  end
  for _, arm in ipairs(t.plan.taps) do
    if not cover_arm(t, arm) then
      return false
    end
  end
  local connected, left = {}, {}
  local reach = prototypes.entity["small-electric-pole"].get_max_wire_distance()
  for _, p in ipairs(t.g.grids) do
    if p.id == t.net then
      connected[#connected + 1] = p
    end
  end
  for _, p in ipairs(t.poles) do
    if not pole_allowed(t, p.x, p.y) then
      return false
    end
    left[#left + 1] = p
  end
  while #left > 0 do
    local best, index, start
    for i, goal in ipairs(left) do
      for _, p in ipairs(connected) do
        local d = dist2(goal.x, goal.y, p.x, p.y)
        if not best or d < best then
          best, index, start = d, i, p
        end
      end
    end
    local dest = left[index]
    local span = min(reach, start.reach or reach)
    if best <= span ^ 2 then
      table.remove(left, index)
    else
      local bx, by, score
      for x = floor(start.x - span), floor(start.x + span) do
        for y = floor(start.y - span), floor(start.y + span) do
          local d = dist2(x + 0.5, y + 0.5, dest.x, dest.y)
          if
            d < best
            and (not score or d < score)
            and dist2(x + 0.5, y + 0.5, start.x, start.y) <= span ^ 2
            and clear(t, x, y)
            and pole_allowed(t, x + 0.5, y + 0.5)
          then
            bx, by, score = x, y, d
          end
        end
      end
      if not bx or #t.poles >= 80 then
        return false
      end
      dest = R.put(t, "small-electric-pole", bx, by, nil, { link = true })
    end
    connected[#connected + 1] = dest
    t.plan.links[#t.plan.links + 1] = { { start.x, start.y }, { dest.x, dest.y } }
  end
  return true
end

function R.valid(p, plan, entities)
  local grid = plan.grid
  if not (grid.valid and grid.surface == p.surface and grid.force == p.force and powered(grid)) then
    return false, "grid"
  end
  -- Check poles added between the proposal and approval too. Auto-wiring
  -- a new pole must not combine the chosen grid with an unrelated one.
  local reach = prototypes.entity["small-electric-pole"].get_max_wire_distance()
  local zones = { zones = Scanner.read_map_tags({ surface = p.surface.name }).no_ai }
  if forbidden(zones, grid.position.x, grid.position.y) then
    return false, "grid"
  end
  for _, spec in ipairs(entities) do
    if forbidden(zones, spec.x, spec.y) then
      return false, "route"
    end
    if spec.n == "small-electric-pole" then
      local poles = p.surface.find_entities_filtered({
        position = { spec.x, spec.y },
        radius = reach,
        type = "electric-pole",
        force = p.force,
      })
      for _, pole in ipairs(poles) do
        if
          pole.electric_network_id ~= grid.electric_network_id
          and dist2(pole.position.x, pole.position.y, spec.x, spec.y)
            <= pole.prototype.get_max_wire_distance(pole.quality) ^ 2
        then
          return false, "grid"
        end
      end
    end
  end
  for _, tap in ipairs(plan.taps) do
    local e = tap.entity
    if
      not (e.valid and e.force == p.force and e.surface == p.surface)
      or forbidden(zones, e.position.x, e.position.y)
    then
      return false, "lost"
    end
    local spec = entities[tap.index]
    local d = directions[1 + spec.d / 4]
    if e.surface.find_entity(e.name, { tap.x + d[1], tap.y + d[2] }) ~= e then
      return false, "lost"
    end
    if e.type == "container" or e.type == "logistic-container" then
      if S.amount(S.chest(e), tap.item) < plan.reserve[e.unit_number][tap.item] then
        return false, "lost"
      end
    elseif e.type == "transport-belt" and tap.direction ~= e.direction then
      return false, "lost"
    elseif e.type == "assembling-machine" or e.type == "furnace" then
      local recipe = e.get_recipe()
      local produces = S.amount(e.get_output_inventory(), tap.item) > 0
      if recipe then
        for _, v in pairs(recipe.products) do
          if v.name == tap.item then
            produces = true
          end
        end
      end
      if not produces then
        return false, "lost"
      end
    end
  end
  return true
end
return R
