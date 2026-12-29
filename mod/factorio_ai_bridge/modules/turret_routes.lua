-- Plan additions on charted ground. Every position and the original source
-- are checked again just before the engineer takes an item from the backpack.
local L = require("modules.robot_sites")
local F = require("modules.factory_state")
local Power = require("modules.line_routes")
local util = require("modules.util")
local R = {}
local floor, abs, min, max = math.floor, math.abs, math.min, math.max
local dirs = { { 1, 0, 4 }, { 0, 1, 8 }, { -1, 0, 12 }, { 0, -1, 0 } }
local fuels = { ["light-oil"] = true, ["heavy-oil"] = true, ["crude-oil"] = true }
local function same(a, b)
  return a.x == b.x and a.y == b.y
end
local function charted(p, q)
  return p.force.is_chunk_charted(p.surface, { floor(q.x / 32), floor(q.y / 32) })
end
function R.allowed(p, e, z)
  return L.allowed(p, e, z) and charted(p, e.position)
end
local function enabled(p, name)
  local r = p.force.recipes[name]
  return r and r.enabled
end
local function available(p, c, item)
  if c.get_item_count(item) > 0 then
    return true
  end
  return #F.sources(p, "factory", item) > 0
end
local function d1(a, b)
  return abs(a.x - b.x) + abs(a.y - b.y)
end
local function sorted(list)
  table.sort(list, function(a, b)
    if a.distance ~= b.distance then
      return a.distance < b.distance
    end
    if a.source.unit_number ~= b.source.unit_number then
      return a.source.unit_number < b.source.unit_number
    end
    if a.start.x ~= b.start.x then
      return a.start.x < b.start.x
    end
    return a.start.y < b.start.y
  end)
  return list
end
-- Min-heap A*. The search budget bounds one planning pass on crowded saves.
local function search(start, estimate, goal, neighbors, budget)
  local heap, best = {}, {}
  local function put(parent, q, cost, parts)
    local k = floor(q.x) * 4194304 + floor(q.y)
    local g = (parent and parent.g or 0) + cost
    if best[k] and best[k] <= g then
      return
    end
    best[k] = g
    local v = { parent = parent, q = q, g = g, score = g + estimate(q), key = k, parts = parts }
    local i = #heap + 1
    while i > 1 and heap[floor(i / 2)].score > v.score do
      heap[i] = heap[floor(i / 2)]
      i = floor(i / 2)
    end
    heap[i] = v
  end
  put(nil, start, 0)
  while #heap > 0 and budget.left > 0 do
    local v = heap[1]
    local last = table.remove(heap)
    if #heap > 0 then
      local i = 1
      while i * 2 <= #heap do
        local j = i * 2
        if heap[j + 1] and heap[j + 1].score < heap[j].score then
          j = j + 1
        end
        if last.score <= heap[j].score then
          break
        end
        heap[i] = heap[j]
        i = j
      end
      heap[i] = last
    end
    if best[v.key] == v.g then
      budget.left = budget.left - 1
      if goal(v.q) then
        local stack, path = {}, {}
        while v.parent do
          stack[#stack + 1] = v.parts
          v = v.parent
        end
        for i = #stack, 1, -1 do
          for _, part in ipairs(stack[i]) do
            path[#path + 1] = part
          end
        end
        return path
      end
      neighbors(v, put)
    end
  end
end
local function isolated(p, q, net, reach)
  for _, e in
    pairs(
      p.surface.find_entities_filtered({ position = q, radius = reach, force = p.force, type = "electric-pole" })
    )
  do
    if
      e.electric_network_id ~= net and util.dist(q, e.position) <= e.prototype.get_max_wire_distance(e.quality)
    then
      return false
    end
  end
  return true
end
local function power_path(p, z, g, source, item, budget)
  local proto = prototypes.entity[item]
  local reach = proto.get_max_wire_distance("normal")
  local supply = proto.get_supply_area_distance("normal")
  local start = source.position
  local net = source.electric_network_id
  local function goal(q)
    return q ~= start and abs(q.x - g.position.x) < supply + 0.98 and abs(q.y - g.position.y) < supply + 0.98
  end
  local cache = {}
  local function nearby(v, put)
    local q = v.q
    local span = q == start and min(reach, source.prototype.get_max_wire_distance(source.quality)) or reach
    local function try(x, y)
      local row = L.row(item, floor(x) + 0.5, floor(y) + 0.5)
      local u = row.position
      local len = util.dist(q, u)
      if len == 0 or len > span then
        return
      end
      local key = u.x .. "/" .. u.y
      if cache[key] == nil then
        cache[key] = L.free(p, row, z) and isolated(p, u, net, reach)
      end
      if cache[key] then
        put(v, u, 1 + len / (reach * 12), { row })
      end
    end
    local dist = util.dist(q, g.position)
    for step = 1, 3 do
      local f = min(1, (span - step * 0.75) / max(1, dist))
      try(q.x + (g.position.x - q.x) * f, q.y + (g.position.y - q.y) * f)
    end
    -- Include off-axis spans so an occupied center or lake can be bypassed.
    for j = 0, 15 do
      local a = j * math.pi / 8
      for _, r in ipairs({ span - 0.65, min(3, span - 0.65) }) do
        try(q.x + math.cos(a) * r, q.y + math.sin(a) * r)
      end
    end
  end
  return search(start, function(q)
    return util.dist(q, g.position) / reach
  end, goal, nearby, budget)
end
function R.power(p, c, g, z)
  local item = "small-electric-pole"
  if
    enabled(p, "medium-electric-pole")
    and (not enabled(p, item) or available(p, c, "medium-electric-pole") and not available(p, c, item))
  then
    item = "medium-electric-pole"
  end
  if not enabled(p, item) then
    return nil, "No usable power-pole recipe."
  end
  local sources = {}
  for _, r in ipairs({ 64, 192, 512, false }) do
    local opts = { type = "electric-pole", force = p.force }
    if r then
      opts.position = g.position
      opts.radius = r
    end
    for _, e in pairs(p.surface.find_entities_filtered(opts)) do
      if R.allowed(p, e, z) and Power.powered(e) then
        sources[#sources + 1] = { source = e, start = e.position, distance = util.dist(e.position, g.position) }
      end
    end
    if #sources > 0 then
      break
    end
  end
  if #sources == 0 then
    return nil, "No live power grid on charted ground."
  end
  local budget = { left = 650 }
  for i, s in ipairs(sorted(sources)) do
    if i > 10 or budget.left <= 0 then
      break
    end
    local path = power_path(p, z, g, s.source, item, budget)
    if path and #path > 0 then
      s.net = s.source.electric_network_id
      s.reach = prototypes.entity[item].get_max_wire_distance("normal")
      s.path = path
      return s
    end
  end
  return nil, "No safe pole route without merging grids. Check blocked tiles or an inactive network."
end
local function fluid(e, i)
  if e.has_fluid_segment(i) then
    return e.get_fluid_segment_fluid(i)
  end
  return e.get_fluid(i)
end
local function ports(e, i)
  return e.get_fluid_box_pipe_connections(i) or {}
end
local function free_port(c)
  return not c.target and c.connection_type == "normal" and c.target_position
end
local function related(plan, e, i)
  return (e == plan.source and i == plan.index)
    or (i == 1 and plan.targets[e.unit_number])
    or plan.placed[e.unit_number]
end
-- A pipe can connect on all four sides. Reject even empty foreign ports:
-- a refinery may change recipe or a dry water line may refill later.
local function clean(p, plan, q)
  for _, e in
    pairs(p.surface.find_entities_filtered({ area = { { q.x - 1.42, q.y - 1.42 }, { q.x + 1.42, q.y + 1.42 } } }))
  do
    if e.type == "entity-ghost" and next(e.ghost_prototype.fluidbox_prototypes or {}) then
      return false
    end
    for i = 1, e.fluids_count or 0 do
      if not related(plan, e, i) then
        for _, c in pairs(ports(e, i)) do
          if free_port(c) and same(c.target_position, q) then
            return false
          end
        end
      end
    end
  end
  return true
end
local function fits(plan, q)
  local b = plan.extent
  return not b
    or (
      max(b.right_bottom.x, q.x + 0.5) - min(b.left_top.x, q.x - 0.5) <= plan.limit
      and max(b.right_bottom.y, q.y + 0.5) - min(b.left_top.y, q.y - 0.5) <= plan.limit
    )
end
local function pipe_path(p, z, plan, goals, budget)
  local cache = {}
  local function clear(q)
    local key = q.x .. "/" .. q.y
    if cache[key] == nil then
      cache[key] = fits(plan, q) and L.free(p, L.row("pipe", q.x, q.y), z) and clean(p, plan, q)
    end
    return cache[key]
  end
  local function advance(q, d, n)
    return { x = q.x + n * d[1], y = q.y + n * d[2] }
  end
  -- Estimate against the entire manifold without scanning every outlet per node.
  local left, right, top, bottom = math.huge, -math.huge, math.huge, -math.huge
  local exits = {}
  for _, g in ipairs(goals) do
    left, right, top, bottom = min(left, g.x), max(right, g.x), min(top, g.y), max(bottom, g.y)
    exits[floor(g.x) * 4194304 + floor(g.y)] = true
  end
  local function estimate(q)
    return 1.04 * (max(0, left - q.x, q.x - right) + max(0, top - q.y, q.y - bottom))
  end
  if not clear(plan.start) then
    return
  end
  local span = enabled(p, "pipe-to-ground")
      and min(10, prototypes.entity["pipe-to-ground"].max_underground_distance or 0)
    or 0
  local function nearby(v, put)
    for _, d in ipairs(dirs) do
      local b = advance(v.q, d, 1)
      if clear(b) then
        put(v, b, 1, { L.row("pipe", b.x, b.y) })
        if span > 0 and not clear(advance(v.q, d, 2)) then
          for n = 3, span + 1 do
            local a, last = advance(v.q, d, n), advance(v.q, d, n + 1)
            if clear(a) and clear(last) then
              local enter = L.row("pipe-to-ground", b.x, b.y, (d[3] + 8) % 16)
              local exit = L.row("pipe-to-ground", a.x, a.y, d[3])
              -- Never steal an existing underground connection.
              if
                p.surface.count_entities_filtered({
                    position = b,
                    radius = span + 1,
                    name = "pipe-to-ground",
                    limit = 1,
                  })
                  == 0
                and p.surface.count_entities_filtered({
                    position = a,
                    radius = span + 1,
                    name = "pipe-to-ground",
                    limit = 1,
                  })
                  == 0
              then
                put(v, last, n + 4, { enter, exit, L.row("pipe", last.x, last.y) })
              end
              break
            end
          end
        end
      end
    end
  end
  local rest = search(plan.start, estimate, function(q)
    return exits[floor(q.x) * 4194304 + floor(q.y)]
  end, nearby, budget)
  if not rest then
    return
  end
  table.insert(rest, 1, L.row("pipe", plan.start.x, plan.start.y))
  left, right, top, bottom = plan.start.x, plan.start.x, plan.start.y, plan.start.y
  if plan.extent then
    left, right = plan.extent.left_top.x, plan.extent.right_bottom.x
    top, bottom = plan.extent.left_top.y, plan.extent.right_bottom.y
  end
  for _, part in ipairs(rest) do
    local q = part.position
    left, right = min(left, q.x - 0.5), max(right, q.x + 0.5)
    top, bottom = min(top, q.y - 0.5), max(bottom, q.y + 0.5)
  end
  if right - left <= plan.limit and bottom - top <= plan.limit then
    return rest
  end
end
-- A blueprint can already contain an empty pipe run linking several guns.
-- Trace both ends before filling it. A tank, pump or machine on this side
-- makes its intended contents ambiguous, so leave that network alone.
local function manifold(p, g, z)
  local queue, targets, goals = { g }, { [g.unit_number] = true }, {}
  local fuel
  for _, e in ipairs(queue) do
    if
      not R.allowed(p, e, z)
      or (e.name ~= "pipe" and e.name ~= "pipe-to-ground" and e.name ~= "flamethrower-turret")
    then
      return
    end
    local actual = fluid(e, 1)
    if actual and actual.amount > 0 then
      return
    end
    local buffered = e.name == "flamethrower-turret" and e.get_fluid(2)
    if buffered then
      if fuel and fuel ~= buffered.name then
        return
      end
      fuel = buffered.name
    end
    for _, v in pairs(ports(e, 1)) do
      if free_port(v) then
        goals[#goals + 1] = v.target_position
      elseif v.target then
        local id = v.target.unit_number
        if not id then
          return
        end
        if not targets[id] then
          targets[id] = true
          queue[#queue + 1] = v.target
        end
      end
    end
  end
  return goals, targets, fuel
end
local function bounds(a, b)
  if not b then
    return a
  end
  return {
    left_top = { x = min(a.left_top.x, b.left_top.x), y = min(a.left_top.y, b.left_top.y) },
    right_bottom = { x = max(a.right_bottom.x, b.right_bottom.x), y = max(a.right_bottom.y, b.right_bottom.y) },
  }
end
function R.oil(p, c, g, z)
  local goals, targets, fuel = manifold(p, g, z)
  if not goals then
    return nil, "Existing feed has other equipment or incompatible fluid. Check the feed before connecting."
  end
  if #goals == 0 then
    return nil, "No free fuel port."
  end
  if not enabled(p, "pipe") then
    return nil, "Pipe recipe unavailable."
  end
  local extent = g.get_fluid_segment_extent_bounding_box(1)
  local sources = {}
  local limit = prototypes.utility_constants.default_pipeline_extent or 320
  local types =
    { "pipe", "pipe-to-ground", "storage-tank", "pump", "mining-drill", "assembling-machine", "fluid-turret" }
  for _, r in ipairs({ 48, 144, math.ceil(limit * 1.42) }) do
    local list =
      p.surface.find_entities_filtered({ type = types, position = g.position, radius = r, force = p.force })
    for _, e in pairs(list) do
      if e ~= g and e.fluids_count > 0 and R.allowed(p, e, z) then
        for i = 1, e.fluids_count do
          local connections = ports(e, i)
          if next(connections) then
            local oil = fluid(e, i)
            if oil and oil.amount > 0 and fuels[oil.name] and (not fuel or fuel == oil.name) then
              for _, v in pairs(connections) do
                if free_port(v) and v.flow_direction ~= "input" and charted(p, v.target_position) then
                  sources[#sources + 1] = {
                    source = e,
                    index = i,
                    gun = g,
                    targets = targets,
                    extent = extent,
                    source_direction = e.direction,
                    source_position = e.position,
                    fuel = oil.name,
                    placed = {},
                    start = v.target_position,
                    distance = d1(v.target_position, g.position),
                    limit = limit,
                  }
                end
              end
            end
          end
        end
      end
    end
    if #sources > 0 then
      break
    end
  end
  if #sources == 0 then
    return nil, "No available crude, heavy or light oil outlet within pipeline reach."
  end
  local budget = { left = 6000 }
  for i, s in ipairs(sorted(sources)) do
    if i > 32 or budget.left <= 0 then
      break
    end
    if s.source.has_fluid_segment(s.index) then
      s.extent = bounds(extent, s.source.get_fluid_segment_extent_bounding_box(s.index))
    end
    local path = pipe_path(p, z, s, goals, budget)
    if path then
      s.path = path
      s.finish = path[#path].position
      return s
    end
  end
  return nil, "No isolated pipe route. Check space, fluid conflicts and pipeline length."
end
function R.valid(p, plan, row, z)
  if not R.allowed(p, plan.source, z) then
    return false
  end
  local q = row.pos
  if plan.net then
    return plan.source.electric_network_id == plan.net
      and Power.powered(plan.source)
      and isolated(p, q, plan.net, plan.reach)
  end
  if
    not plan.gun.valid
    or not same(plan.source.position, plan.source_position)
    or plan.source.direction ~= plan.source_direction
    or plan.source.fluids_count < plan.index
  then
    return false
  end
  if same(q, plan.finish) then
    local goals, targets, fuel = manifold(p, plan.gun, z)
    if not goals or (fuel and fuel ~= plan.fuel) then
      return false
    end
    local connected = false
    for _, v in ipairs(goals) do
      if same(q, v) then
        connected = true
      end
    end
    if not connected then
      return false
    end
    plan.targets = targets
  end
  local oil = fluid(plan.source, plan.index)
  if not oil or oil.name ~= plan.fuel or oil.amount <= 0 then
    return false
  end
  if row.name == "pipe-to-ground" then
    for _, e in pairs(p.surface.find_entities_filtered({ position = q, radius = 11, name = "pipe-to-ground" })) do
      if not plan.placed[e.unit_number] then
        return false
      end
    end
  end
  return fits(plan, q) and clean(p, plan, q)
end
function R.read(g)
  local s = { id = g.unit_number, name = g.name, x = g.position.x, y = g.position.y, ready = false }
  if g.name == "laser-turret" then
    s.energy = math.floor(g.energy or 0)
    s.powered = Power.powered(g) or false
    s.ready = s.powered
      and s.energy > 0
      and g.status ~= defines.entity_status.no_power
      and g.status ~= defines.entity_status.low_power
  else
    local oil = fluid(g, 1)
    local buffer = g.get_fluid(2)
    s.fuel = oil and oil.name
    s.stored = oil and floor(oil.amount * 100) / 100 or 0
    s.buffer = buffer and floor(buffer.amount * 100) / 100 or 0
    s.connected = false
    for _, v in pairs(ports(g, 1)) do
      if v.target then
        s.connected = true
      end
    end
    s.ready = s.connected and fuels[s.fuel] == true and s.stored > 0 and s.buffer > 0 and buffer.name == s.fuel
  end
  if g.status == defines.entity_status.disabled_by_control_behavior or g.active == false then
    s.disabled = true
    s.ready = false
  end
  return s
end
return R
