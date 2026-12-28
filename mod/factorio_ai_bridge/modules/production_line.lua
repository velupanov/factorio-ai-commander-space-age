-- Connected lines are planned from current game objects. The model supplies
-- only a product, number of rows, and optionally an anchor and build mode.
local S = require("modules.materials")
local R = require("modules.line_routes")
local Opportunities = require("modules.opportunities")
local L = {}
local smelt = { ["iron-plate"] = true, ["copper-plate"] = true, ["stone-brick"] = true, ["steel-plate"] = true }
local function describe(force, item)
  local furnace = smelt[item]
  local machine = furnace and "stone-furnace" or "assembling-machine-1"
  local r, yield = S.recipe(force, item, machine)
  if not r or #r.ingredients == 0 or #r.ingredients > (furnace and 1 or 4) then
    return
  end
  local info = { item = item, machine = machine, inputs = {}, yield = yield, furnace = furnace }
  for _, ing in ipairs(r.ingredients) do
    info.inputs[#info.inputs + 1] = { name = ing.name, amount = ing.amount }
  end
  if furnace then
    info.inputs[2] = { name = "coal", amount = 1 }
  end
  return info
end

local function candidates(p, root)
  local wanted = {}
  local function visit(node, depth)
    for _, ing in ipairs(node.inputs) do
      wanted[ing.name] = true
      if depth < 2 then
        local sub = describe(p.force, ing.name)
        if sub and #sub.inputs <= 2 then
          visit(sub, depth + 1)
        end
      end
    end
  end
  visit(root, 0)
  return wanted
end

-- Prefer an existing supply. Expand up to two layers of missing intermediates
-- into physical machines, including furnaces with a separate coal lane.
local function resolve(g, root, count)
  local missing = {}
  local nodes = 0
  local function visit(node, units, depth)
    nodes = nodes + 1
    if nodes > 7 then
      return false
    end
    local ready = true
    for _, ing in ipairs(node.inputs) do
      ing.required = units * ing.amount
      local supplied = false
      for _, source in ipairs(g.sources[ing.name] or {}) do
        if R.enough(source, ing.name, ing.required) then
          supplied = true
          break
        end
      end
      if not supplied or ing.expand then
        local sub = depth < 2 and describe(g.force, ing.name)
        if sub and #sub.inputs <= 2 and visit(sub, math.ceil(ing.required / sub.yield), depth + 1) then
          ing.make = sub
        else
          if depth == 0 then
            missing[ing.name] = ing.required
          end
          ready = false
        end
      end
    end
    return ready
  end
  visit(root, count, 0)
  if nodes > 7 then
    return { error = "complex" }
  end
  if next(missing) then
    return { error = "feeds", feeds = missing }
  end
end

local function machine(t, node, x, y)
  local spec = { size = node.furnace and 2 or 3 }
  if not node.furnace then
    spec.recipe = node.item
  end
  local e = R.put(t, node.machine, x, y, 0, spec)
  if not e then
    return
  end
  t.plan.machines[#t.plan.machines + 1] = { x = e.x, y = e.y, n = e.n, item = node.item }
  return e
end

local function add_input(t, ing, port)
  if not port then
    return false
  end
  local node = ing.make
  if not node then
    t.inputs[#t.inputs + 1] = port
    return true
  end
  local sign, x, y = port.sign, port.x, port.y
  local cy = y - sign * (node.furnace and 2 or 3)
  local north = node.furnace and (sign == 1 and cy - 1 or cy) or cy - 1
  if
    not machine(t, node, x - 1, north)
    or not R.put(t, "inserter", x, y - sign, sign == 1 and 0 or 8, { filter = node.item })
  then
    return false
  end
  t.plan.intermediates[#t.plan.intermediates + 1] = node.item
  for i, v in ipairs(node.inputs) do
    local offset = i == 1 and -2 or (node.furnace and 1 or 2)
    local ix = x + offset
    local py = cy + (node.furnace and -sign or sign)
    if
      not R.put(t, "inserter", ix, cy, i == 1 and 12 or 4, { filter = v.name })
      or not R.put(t, "small-electric-pole", ix, py)
    then
      return false
    end
    local lane = R.lane(t, v.name, ix + (i == 1 and -1 or 1), cy, cy, sign, v.required)
    if not add_input(t, v, lane) then
      return false
    end
  end
  return true
end

local function layout(t, root, count, x, y, mask, swap)
  local east = root.furnace and 4 or 5
  local out = root.furnace and 2 or 3
  local n = #root.inputs
  local ports = {}
  for i = 1, n do
    local pos = swap and (i % 2 == 1 and i + 1 <= n and i + 1 or i % 2 == 0 and i - 1 or i) or i
    local sign = math.floor(mask / 2 ^ (i - 1)) % 2 == 0 and 1 or -1
    local left = pos % 2 == 1
    local dy = pos > 2 and 2 or 1
    ports[i] = {
      arm = left and 1 or east,
      dy = dy,
      dir = left and 12 or 4,
      sign = sign,
      long = pos > 2,
      x = x + (left and 1 or east) + (left and -dy or dy),
    }
  end
  for row = 0, count - 1 do
    local top = y + row * 6
    if not machine(t, root, x + 2, top) then
      return false
    end
    for i, ing in ipairs(root.inputs) do
      local port = ports[i]
      if
        not R.put(
          t,
          port.long and "long-handed-inserter" or "inserter",
          x + port.arm,
          top + port.dy,
          port.dir,
          { filter = ing.name }
        )
      then
        return false
      end
    end
    if not R.put(t, "inserter", x + out, top - 1, 8, { filter = root.item }) then
      return false
    end
    local chest = R.put(t, "iron-chest", x + out, top - 2)
    if not chest then
      return false
    end
    t.plan.outputs[#t.plan.outputs + 1] = { x = chest.x, y = chest.y }
    if not R.put(t, "small-electric-pole", x + 1, top) then
      return false
    end
    if n > 1 and not R.put(t, "small-electric-pole", x + east, top) then
      return false
    end
  end
  for i, ing in ipairs(root.inputs) do
    local port = ports[i]
    local first = y + port.dy
    local lane = R.lane(
      t,
      ing.name,
      port.x,
      first,
      first + 6 * (count - 1),
      port.sign,
      ing.required,
      n <= 2 and (port.dir == 12 and -1 or 1) or nil
    )
    if not add_input(t, ing, lane) then
      return false
    end
  end
  return true
end

local function positions(p, a)
  if a.x then
    return { { a.x, a.y } }
  end
  local x, y = math.floor(p.position.x), math.floor(p.position.y)
  local spots = {}
  for _, r in ipairs({ 6, 14, 24, 34 }) do
    for _, dx in ipairs({ r, -r - 6 }) do
      for _, dy in ipairs({ 3, -6 * a.count, 12, -6 * a.count - 10 }) do
        spots[#spots + 1] = { x + dx, y + dy }
      end
    end
    spots[#spots + 1] = { x - 3, y + r }
    spots[#spots + 1] = { x - 3, y - r - 6 * a.count }
  end
  return spots
end

local function summary(t, o)
  local plan = t.plan
  local inputs = {}
  local feed = {}
  for _, tap in ipairs(plan.taps) do
    local pos = tap.entity.position
    inputs[#inputs + 1] = ("%s from %s (%g, %g)"):format(tap.item, tap.entity.name, pos.x, pos.y)
    feed[tap.item] = (feed[tap.item] or 0) + tap.amount
  end
  local power = plan.grid.position
  local text = plan.upgrade or ("Build %d connected %s row(s). "):format(o.count, o.item)
  if #plan.intermediates > 0 then
    text = text .. "Also make " .. table.concat(plan.intermediates, ", ") .. ". "
  end
  if #inputs > 0 then
    text = text .. "Continuous feeds: " .. table.concat(inputs, "; ") .. ". "
  end
  text = text .. ("Use power at (%g, %g)."):format(power.x, power.y)
  if plan.outputs[1] then
    text = text .. (" Output chest at (%g, %g)."):format(plan.outputs[1].x, plan.outputs[1].y)
  end
  return text, feed
end

function L.prepare(p, o, a, check)
  local root = describe(p.force, a.item)
  if not root then
    return { error = "line" }
  end
  local splitter = p.force.recipes["splitter"]
  if a.count > 1 and #root.inputs <= 2 and not (splitter and splitter.enabled) then
    return { error = "splitter" }
  end
  local g, why = R.scan(p, o.center, candidates(p, root))
  if not g then
    return { error = why }
  end
  if #g.grids == 0 then
    return { error = "grid" }
  end
  local err = resolve(g, root, a.count)
  if err then
    return err
  end
  local reason = "route"
  for _, xy in ipairs(positions(p, a)) do
    local x, y = xy[1], xy[2]
    -- Try both main flow directions and mixed-side feeds, then swap sides.
    local all = 2 ^ #root.inputs - 1
    local tried = {}
    for _, mask in ipairs({ 0, all, 1, all - 1, 2, all - 2 }) do
      if mask >= 0 and mask <= all and not tried[mask] then
        tried[mask] = true
        for pass = 1, (#root.inputs > 1 and 2 or 1) do
          if g.budget <= 0 then
            return { error = reason }
          end
          local t = R.start(g, x + 3, y + 1)
          if
            layout(t, root, a.count, x, y, mask, pass == 2)
            and R.belts(t, pass == 2)
            and R.power(t)
            and #t.entities <= 500
          then
            local res = check(t.entities)
            if not res.error then
              o.line = t.plan
              o.reserve = t.plan.reserve
              o.description, res.feeds = summary(t, o)
              res.connected = true
              return res
            end
            if res.error == "locked" then
              return res
            end
            reason = res.error
          end
        end
      end
    end
  end
  return { error = reason }
end

-- Try free sides of an existing stalled assembler. The original machine,
-- inserters, recipe and belts stay untouched. Each new pickup faces its input.
local sides = { { -1, 0, 12 }, { 1, 0, 4 }, { 0, -1, 0 }, { 0, 1, 8 } }
local function retrofit(t, goal, turn)
  local target = goal.entity
  local x, y = math.floor(target.position.x), math.floor(target.position.y)
  t.power_points = goal.burner and {} or { target.position }
  t.plan.burner = goal.burner
  t.plan.target = target
  t.plan.x, t.plan.y = target.position.x, target.position.y
  t.plan.machines[1] =
    { n = target.name, x = t.plan.x, y = t.plan.y, item = goal.item, before = target.products_finished }
  t.plan.upgrade = ("Repair %s at (%g, %g) with %s. "):format(goal.item, t.plan.x, t.plan.y, goal.reason)
  local function socket(ing, index)
    local offset = (turn + index - 1) % 4
    for j = 0, 3 do
      local side = sides[1 + (offset + j) % 4]
      local dx, dy, d = side[1], side[2], side[3]
      for _, shift in ipairs({ 0, -1, 1 }) do
        local ix, iy = x + 2 * dx + dy * shift, y + 2 * dy + dx * shift
        if goal.burner then
          ix = x + (dx < 0 and -2 or dx > 0 and 1 or math.min(0, shift))
          iy = y + (dy < 0 and -2 or dy > 0 and 1 or math.min(0, shift))
        end
        local bx, by = ix + dx, iy + dy
        if R.clear(t, ix, iy) and R.clear(t, bx, by) then
          local arm = R.put(
            t,
            "inserter",
            ix,
            iy,
            ing and d or (d + 8) % 16,
            { link = true, filter = ing and ing.name or goal.item }
          )
          if not arm then
            return false
          end
          t.power_points[#t.power_points + 1] = arm
          if not ing then
            local chest = R.put(t, "iron-chest", bx, by, 0, { link = true })
            if not chest then
              return false
            end
            t.plan.outputs[1] = { x = chest.x, y = chest.y }
            return true
          end
          if not R.put(t, "transport-belt", bx, by, (d + 8) % 16, { link = true }) then
            return false
          end
          local sign = dy ~= 0 and -dy or turn < 4 and 1 or -1
          return add_input(t, ing, { item = ing.name, x = bx, y = by, sign = sign, amount = ing.required })
        end
      end
    end
    return false
  end
  for i, ing in ipairs(goal.inputs) do
    if not socket(ing, i) then
      return false
    end
  end
  return goal.outlet or socket(nil, #goal.inputs + 1)
end

function L.upgrade(p, o, goal, check)
  local root = { inputs = goal.inputs }
  local g, why = R.scan(p, o.center, candidates(p, root), goal.entity)
  if not g then
    return { error = why }
  end
  if #g.grids == 0 then
    return { error = "grid" }
  end
  local err = resolve(g, root, 1)
  if err then
    return err
  end
  local pos = goal.entity.position
  local reason = "route"
  for turn = 0, 7 do
    local t = R.start(g, pos.x, pos.y, goal.entity.electric_network_id)
    if not t then
      return { error = "grid" }
    end
    if
      retrofit(t, goal, turn)
      and R.belts(t, turn >= 4)
      and R.power(t)
      and #t.entities > 0
      and #t.entities <= 500
    then
      local res = check(t.entities)
      if not res.error then
        o.line = t.plan
        o.item, o.count = goal.item, 1
        o.reserve = t.plan.reserve
        o.description, res.feeds = summary(t, o)
        res.connected = true
        return res
      end
      if res.error == "locked" then
        return res
      end
      reason = res.error
    end
    if g.budget <= 0 then
      break
    end
  end
  return { error = reason }
end

function L.workshop(p, o)
  return R.station(p, o)
end

function L.valid(p, o)
  local target = o.line.target
  if target then
    if not target.valid or target.surface ~= p.surface or target.force ~= p.force then
      return false
    end
    local r = Opportunities.recipe(target)
    if not r or r.name ~= o.item or target.position.x ~= o.line.x or target.position.y ~= o.line.y then
      return false
    end
  end
  return R.valid(p, o.line, o.build.entities)
end

function L.start_job(o, job)
  job.taps = {}
  for _, e in ipairs(job.entities) do
    if e.filter then
      e.enforce_filter = true
    end
  end
  for _, tap in ipairs(o.line.taps) do
    job.taps[tap.index] = true
  end
end

-- Don't announce success at the ghost/placement stage. Require real output
-- from each new row, powered devices, and a live path back to the chosen grid.
local function check_output(p, o)
  local plan = o.line
  local surface = p.surface
  if not plan.grid.valid or not R.powered(plan.grid) then
    return "The selected grid is offline."
  end
  local net = plan.grid.electric_network_id
  for _, tap in ipairs(plan.taps) do
    if not tap.entity.valid then
      return "The " .. tap.item .. " source was removed."
    end
  end
  for _, spec in ipairs(o.build.entities) do
    local e = surface.find_entity(spec.n, { spec.x, spec.y })
    if not e or e.force ~= p.force then
      return ("Waiting for %s at (%g, %g)."):format(spec.n, spec.x, spec.y)
    end
    if (e.type == "transport-belt" or e.type == "inserter" or e.type == "splitter") and e.direction ~= spec.d then
      return ("A %s turned at (%g, %g)."):format(spec.n, spec.x, spec.y)
    end
    if e.type == "inserter" and spec.f then
      local filter = e.get_filter(1)
      if not e.use_filters or not filter or filter.name ~= spec.f then
        return ("Check the %s filter at (%g, %g)."):format(spec.f, spec.x, spec.y)
      end
    end
    if e.type == "inserter" or e.type == "assembling-machine" or e.type == "electric-pole" then
      if e.electric_network_id ~= net then
        return ("Power is disconnected at (%g, %g)."):format(spec.x, spec.y)
      end
    end
  end
  if plan.target then
    if not plan.target.valid then
      return "The selected machine was removed."
    end
    local recipe = Opportunities.recipe(plan.target)
    if not recipe or recipe.name ~= o.item then
      return "The selected recipe changed."
    end
    if not plan.burner and plan.target.electric_network_id ~= net then
      return "The selected machine has no grid connection."
    end
  end
  for _, m in ipairs(plan.machines) do
    local machine = surface.find_entity(m.n, { m.x, m.y })
    if not machine or machine.products_finished <= (m.before or 0) then
      for _, tap in ipairs(plan.taps) do
        local src = tap.entity
        if
          (src.type == "container" or src.type == "logistic-container") and S.amount(S.chest(src), tap.item) == 0
        then
          return ("The %s supply at (%g, %g) is empty. Check or refill it."):format(
            tap.item,
            src.position.x,
            src.position.y
          )
        end
      end
      return ("Waiting for %s at (%g, %g). Check feeds and power."):format(m.item, m.x, m.y)
    end
  end
  for _, pos in ipairs(plan.outputs) do
    local box = surface.find_entity("iron-chest", pos)
    if not box or S.amount(box.get_inventory(defines.inventory.chest), o.item) == 0 then
      return ("Waiting for %s in the output at (%g, %g)."):format(o.item, pos.x, pos.y)
    end
    storage.companion_outputs = storage.companion_outputs or {}
    storage.companion_outputs[box.unit_number] = box
  end
end

function L.verify(p, o, say)
  if o.next_check and game.tick < o.next_check then
    return
  end
  o.next_check = game.tick + 60
  -- Count only physically placed buildings, never ghosts. Sample once per
  -- game second alongside verification instead of scanning on each GUI tick.
  if o.bots then
    o.actual_placed = 0
    for _, spec in ipairs(o.build.entities) do
      local entity = p.surface.find_entity(spec.n, { spec.x, spec.y })
      if entity and entity.force == p.force then
        o.actual_placed = o.actual_placed + 1
      end
    end
  end
  o.verified = 0
  for _, m in ipairs(o.line.machines) do
    local machine = p.surface.find_entity(m.n, { m.x, m.y })
    if machine and machine.force == p.force and machine.products_finished > (m.before or 0) then
      o.verified = o.verified + 1
    end
  end
  local waiting = check_output(p, o)
  o.check_issue = waiting
  if not waiting then
    if o.line.upgrade then
      return ("Verified production. The existing %s machine at (%g, %g) completed a new batch."):format(
        o.item,
        o.line.x,
        o.line.y
      )
    end
    local pos = o.line.outputs[1]
    return ("Verified production on all %d row(s). %s is in the output at (%g, %g)."):format(
      o.count,
      o.item,
      pos.x,
      pos.y
    )
  end
  local elapsed = game.tick - o.test_start
  if elapsed >= 18000 then
    return "Production unverified after five game minutes. " .. waiting
  end
  if elapsed >= 1800 and waiting ~= o.last_issue then
    o.last_issue = waiting
    say(waiting)
  end
end
return L
