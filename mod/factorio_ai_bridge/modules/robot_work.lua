local Survey = require("modules.robot_survey")
local L = require("modules.robot_sites")
local C = require("modules.civil_works")
local B = require("modules.builder")
local S = require("modules.materials")
local A = require("modules.agent_controller")
local util = require("modules.util")
local R = {}
local last, seq = nil, 0
local allowed = {
  roboport = true,
  ["medium-electric-pole"] = true,
  ["small-electric-pole"] = true,
  ["big-electric-pole"] = true,
}
function R.scan(p, a)
  local w, why, input = Survey.make(p, a)
  if not w then
    return { error = why }
  end
  if a.op == "status" then
    return w.report
  end
  seq = seq + 1
  w.id = seq
  last = w
  return { id = seq, terrain = input, op = w.op, report = w.report, charges = w.chargers }
end
R.sample = Survey.sample
local function live(p, e, z)
  return L.allowed(p, e, z)
end
local function matches(p, t, z)
  return live(p, t.entity, z) and t.entity.position.x == t.pos.x and t.entity.position.y == t.pos.y
end
local function adjacent(p, w)
  local seen, groups = {}, {}
  for _, row in ipairs(w.rows) do
    if row.name == "roboport" then
      local x, y = row.position.x, row.position.y
      for _, e in
        pairs(p.surface.find_entities_filtered({
          type = "roboport",
          force = p.force,
          area = { { x - 51, y - 51 }, {
            x + 51,
            y + 51,
          } },
        }))
      do
        if not w.own[e.unit_number] then
          local n = Survey.active(e)
          if n then
            local id = n.network_id
            groups[id] = true
            seen[e.unit_number] = true
          end
        end
      end
    end
  end
  return seen, table_size(groups)
end
local function feeding(p, t, z)
  local f = (storage.companion_robot_factories or {})[t.port]
  if
    not f
    or not L.can_tune(p, f, z)
    or not live(p, t.machine, z)
    or not live(p, t.input, z)
    or not matches(p, t, z)
  then
    return
  end
  local recipe = t.machine.get_recipe()
  local n = Survey.active(f.entity)
  if
    not n
    or not recipe
    or recipe.name ~= t.recipe
    or t.input.pickup_target ~= t.entity
    or t.input.drop_target ~= t.machine
  then
    return
  end
  local gap = t.recipe == "logistic-robot" and f.logistic - n.all_logistic_robots
    or f.construction - n.all_construction_robots
  if t.machine.is_crafting() then
    gap = gap - 1
  end
  for _, arm in ipairs(f.arms) do
    local held = arm.entity.held_stack
    if held and held.valid_for_read and held.name == t.recipe then
      gap = gap - held.count
    end
  end
  return gap - S.amount(t.machine.get_output_inventory(), t.recipe)
end
local function outstanding(t, batch)
  local inv = t.entity.get_inventory(defines.inventory.chest)
  local input = t.machine.get_inventory(defines.inventory.crafter_input)
  local held = t.input.held_stack
  local seed = {}
  for name, amount in pairs(t.parts) do
    local n = amount * batch - S.amount(inv, name) - S.amount(input, name)
    if held and held.valid_for_read and held.name == name then
      n = n - held.count
    end
    if n > 0 then
      seed[name] = n
    end
  end
  return seed
end
-- Before requester research only the engineer can bring robot parts to
-- these boxes. Use ready stock while idle, never block a player job on it.
function R.restock(p, c, s)
  if not s.refill or game.tick % 600 ~= 0 or storage.config.auto_supply == false then
    return
  end
  local z, protect, candidates = L.zones(p), {}, {}
  for key in pairs(s.refill) do
    local f = (storage.companion_robot_factories or {})[key]
    if f and f.entity.valid then
      for _, t in ipairs(f.feeds or {}) do
        if t.entity.valid then
          protect[t.entity.unit_number] = true
          candidates[#candidates + 1] = t
        end
      end
    else
      s.refill[key] = nil
    end
  end
  for _, t in ipairs(candidates) do
    local gap = feeding(p, t, z)
    if gap and gap > 0 then
      for _, batch in ipairs({ math.min(10, gap), 1 }) do
        local seed = outstanding(t, batch)
        if next(seed) then
          local job = {
            action = "network",
            surface = p.surface.name,
            source = "factory",
            handcraft = false,
            radius = 48,
            center = t.pos,
            protect = protect,
            need = seed,
          }
          local plan = S.plan(p, c, job)
          if not next(plan.missing) and not plan.searching and not next(plan.producing) then
            job.robot = {
              op = "restock",
              rows = {},
              index = 1,
              load = { entity = t.entity, pos = t.pos, seed = seed },
              feed = t,
            }
            return job
          end
        end
      end
    end
  end
end
function R.current(p, o)
  local w, z = o.robot, L.zones(p)
  if w.primary and not live(p, w.primary, z) then
    return false
  end
  if w.edit and (not matches(p, w.edit, z) or L.filters(w.edit.entity) ~= w.edit.original) then
    return false
  end
  if w.feed and not feeding(p, w.feed, z) then
    return false
  end
  if w.load and not matches(p, w.load, z) then
    return false
  end
  if w.tune and (not matches(p, w.tune, z) or not L.can_tune(p, w.tune, z)) then
    return false
  end
  for _, r in ipairs(w.guns or {}) do
    if not live(p, r.gun, z) or util.dist(r.gun.position, r.position) > 2 then
      return false
    end
  end
  for _, e in ipairs(w.repower or {}) do
    if not live(p, e, z) then
      return false
    end
  end
  local near, n = adjacent(p, w)
  if n > 1 and not w.merge then
    return false
  end
  for id in pairs(near) do
    if not w.near[id] then
      return false
    end
  end
  return true
end
local function error_result(k)
  return nil, { error = k }
end
function R.prepare(p, c, o, a)
  local w = last
  if not w or w.id ~= a.id or w.owner ~= p.index or w.surface ~= p.surface.index or game.tick - w.tick > 5400 then
    return error_result("site_changed")
  end
  last = nil
  if type(a.layout) ~= "table" or #a.layout > 1000 or ((w.load or w.tune) and #a.layout > 0) then
    return error_result("item")
  end
  local extra = {}
  for _, v in ipairs(a.layout) do
    if
      type(v) ~= "table"
      or not allowed[v[1]]
      or type(v[2]) ~= "number"
      or type(v[3]) ~= "number"
      or v[2] < w.bounds[1]
      or v[3] < w.bounds[2]
      or v[2] >= w.bounds[3]
      or v[3] >= w.bounds[4]
    then
      return error_result("range")
    end
    extra[#extra + 1] = L.row(v[1], v[2], v[3])
  end
  -- Cliff collisions and dynamic objects can differ from their coarse tile
  -- masks. Let the paired planner work around rejected footprints locally.
  local rejected = {}
  for _, row in ipairs(extra) do
    if not L.free(p, row, w.zones) then
      rejected[#rejected + 1] = L.box(row)
    end
  end
  if #rejected > 0 and (w.retries or 0) < 3 then
    w.retries = (w.retries or 0) + 1
    last = w
    return nil, { error = "robot_retry", blocked = rejected }
  end
  local services = w.services
  w.services = {}
  if not L.reserve(p, w, extra) then
    return error_result("robot_route")
  end
  w.rows = extra
  for _, r in ipairs(services) do
    w.rows[#w.rows + 1] = r
  end
  if #w.rows == 0 and not w.load and not w.tune and not w.edit then
    return error_result("robot_covered")
  end
  w.index, w.own, w.reserved, w.zones, w.services = 1, {}, nil, nil, nil
  w.near, w.network_count = adjacent(p, w)
  w.merge = w.network_count > 1
  o.robot, o.need, o.center, o.protect = w, {}, w.center, {}
  local function need(name, n)
    if n > 0 then
      o.need[name] = (o.need[name] or 0) + n
    end
  end
  local function seeds(seed)
    for name, n in pairs(seed or {}) do
      need(name, n)
    end
  end
  if w.load then
    seeds(w.load.seed)
  end
  for _, row in ipairs(w.rows) do
    row.item, row.count = util.item_to_place(row.name)
    if not S.simple(row.item) then
      return error_result("item")
    end
    if
      not (p.force.recipes[row.item] and p.force.recipes[row.item].enabled)
      and not (c and S.amount(c.get_main_inventory(), row.item) > 0)
    then
      return error_result("locked")
    end
    need(row.item, row.count)
    seeds(row.seed)
  end
  local reasons = {}
  if w.merge then
    reasons[#reasons + 1] = "merge_network"
  end
  if w.edit or w.load or w.repower or (w.tune and not w.resume) then
    reasons[#reasons + 1] = "logistics"
  end
  if w.guns and #w.guns > 0 then
    reasons[#reasons + 1] = "supply_turret"
  end
  o.review = #reasons > 0
  local n = o.need.roboport or 0
  local lp = prototypes.entity.roboport.logistic_parameters
  local charge = math.floor(n * lp.charging_station_count * lp.charging_energy * 60 / 1000 + 0.5)
  local msg = ("Robot network %s. %d placements at (%g, %g). %d new roboports. Up to %d kW for charging."):format(
    w.op,
    #w.rows,
    w.center.x,
    w.center.y,
    n,
    charge
  )
  if w.resume then
    msg = msg .. " Resume robot component deliveries."
  elseif w.tune then
    msg = msg
      .. (" Update existing robot inserter limits to %d construction and %d logistics."):format(
        w.tune.construction,
        w.tune.logistic
      )
  end
  if w.merge then
    msg = msg .. (" Join %d existing networks."):format(w.network_count)
  end
  if w.edit then
    msg = msg
      .. (" Set the existing requester at (%g, %g) to %d %s. Keep other filters."):format(
        w.edit.pos.x,
        w.edit.pos.y,
        w.edit.count,
        w.edit.item
      )
  end
  if w.load then
    msg = msg .. (" Load existing port at (%g, %g)."):format(w.load.pos.x, w.load.pos.y)
  end
  if w.repower then
    msg = msg .. (" Restore power to %d existing ports."):format(#w.repower)
  end
  if w.guns then
    msg = msg .. (" Feed %d turrets. %d inaccessible. Stock repair packs."):format(#w.guns, w.skipped)
  end
  if w.factory then
    msg = msg
      .. (" Maintain %d construction and %d logistics robots."):format(w.factory.construction, w.factory.logistic)
      .. (
        w.factory.requests and " Use network supplies for frames and circuits."
        or " I will bring available frames and circuits to the input chests between jobs."
      )
  end
  local plan = S.plan(p, c, o)
  o.missing = plan.missing
  o.description = msg .. " Parts: " .. S.list(o.need) .. "."
  if next(o.missing) then
    o.description = o.description .. " Still needed: " .. S.list(o.missing) .. "."
  end
  return o,
    {
      need = o.need,
      missing = o.missing,
      pickup = plan.pickup,
      placements = #w.rows,
      review_reasons = reasons,
      ports = n,
      charging_kw = charge,
      chargers = w.chargers,
      skipped = w.skipped,
      targets = w.guns and #w.guns or nil,
      x = w.center.x,
      y = w.center.y,
    }
end
local function transfer(c, e, seed)
  local inv = c.get_main_inventory()
  local into =
    e.get_inventory(e.type == "roboport" and defines.inventory.roboport_robot or defines.inventory.chest)
  for item, n in pairs(seed) do
    if
      n > 0 and (S.amount(inv, item) < n or into.get_insertable_count({ name = item, quality = "normal" }) < n)
    then
      return false
    end
  end
  for item, n in pairs(seed) do
    if n > 0 and S.transfer(inv, into, item, n) ~= n then
      return false
    end
  end
  return true
end
local function setup(p, c, r)
  local e = r.entity
  if r.recipe then
    e.set_recipe(r.recipe)
    if not e.get_recipe() or e.get_recipe().name ~= r.recipe then
      return false
    end
  end
  if r.requests and not B.apply_logistic_requests(e, r.requests, false, "normal") then
    return false
  end
  if r.bar then
    B.apply_bar(e, r.bar)
  end
  if r.gate then
    local g = r.gate
    local source = g.port.entity
    if
      not source
      or not source.valid
      or source.force ~= p.force
      or source.surface ~= p.surface
      or util.dist(source.position, g.port.position) > 0.01
    then
      return false
    end
    local q = source.position
    if not B.apply_gate(p.surface, e, { q.x, q.y, g.signal, g.count, "<" }) then
      return false
    end
  end
  if r.seed and not transfer(c, e, r.seed) then
    return false
  end
  return true
end
local function walk(c, q)
  if util.dist(c.position, q) <= math.min(c.reach_distance - 0.5, 6) then
    return false
  end
  A.enqueue("main", { kind = "goto", mate = true, journey = true, position = q, radius = 4 })
  return true
end
local function complete(p, w)
  local n = w.primary and w.primary.valid and Survey.active(w.primary)
  local function same(e)
    local network = Survey.active(e)
    if not network then
      return false
    end
    n = n or network
    return n == network
  end
  for _, row in ipairs(w.rows) do
    local e = row.entity
    if not e.valid or e.force ~= p.force or e.surface ~= p.surface then
      return false, "A placed building changed."
    end
    if e.type == "roboport" and not same(e) then
      return false, "Waiting for a connected powered network."
    end
    if (row.recipe or e.type == "inserter") and (not e.electric_network_id or e.energy <= 0) then
      return false, "Waiting for power."
    end
    if row.gun and e.drop_target ~= row.gun then
      return false, "Check the supply inserter direction."
    end
  end
  for _, e in ipairs(w.repower or {}) do
    if not e.valid or not Survey.active(e) then
      return false, "Check the power source."
    end
  end
  for _, q in ipairs(w.goals or {}) do
    local net = p.surface.find_logistic_network_by_position(q, p.force)
    if not net or (n and net ~= n) then
      return false, ("Check logistic coverage at (%g, %g)."):format(q[1], q[2])
    end
    n = n or net
  end
  return true, n
end
function R.step(p, c, o, say)
  local w = o.robot
  if not w.started then
    if not R.current(p, o) then
      return "Robot network changed. Request a fresh plan."
    end
    w.started, o.supply_trip = true, true
  end
  local r = w.rows[w.index]
  if r then
    o.stage = "constructing"
    local q = r.position
    if walk(c, q) then
      return
    end
    local z = L.zones(p)
    if r.name == "roboport" and not R.current(p, o) then
      return "Network or permissions changed."
    end
    if r.gun and not live(p, r.gun, z) then
      return "The selected turret changed."
    end
    if not L.free(p, r, z) then
      if util.dist(c.position, q) < 3.5 and not r.moved then
        r.moved = true
        for _, d in ipairs({ { 4, 0 }, { -4, 0 }, { 0, 4 }, { 0, -4 } }) do
          local pos = { x = q.x + d[1], y = q.y + d[2] }
          if p.surface.can_place_entity({ name = c.name, position = pos, force = p.force }) then
            A.enqueue("main", { kind = "goto", mate = true, journey = true, position = pos, radius = 0.75 })
            return
          end
        end
      end
      return ("Stopped before %s at (%g, %g). Site obstructed."):format(r.name, q.x, q.y)
    end
    if not C.place(p, c, w, r) then
      return ("Check supplies and space at (%g, %g)."):format(q.x, q.y)
    end
    if r.entity.unit_number then
      w.own[r.entity.unit_number] = true
    end
    if not setup(p, c, r) then
      return ("Check %s at (%g, %g). Setup incomplete."):format(r.name, q.x, q.y)
    end
    w.index = w.index + 1
    return
  end
  if w.tune then
    local t = w.tune
    if w.resume then
      local s = storage.companion_work
      s.refill = s.refill or {}
      s.refill[t.entity.unit_number] = true
      return "Resumed deliveries to the robot factory."
    end
    if walk(c, t.pos) then
      return
    end
    if not R.current(p, o) then
      return "The reviewed robot production settings changed."
    end
    local arms = {}
    for _, arm in ipairs(t.arms) do
      local n = arm.signal == "signal-Y" and t.logistic or t.construction
      arm.entity.get_control_behavior().circuit_condition =
        { first_signal = { type = "virtual", name = arm.signal }, comparator = "<", constant = n }
      arms[#arms + 1] = { entity = arm.entity, signal = arm.signal, pos = arm.pos, count = n }
    end
    t.arms = arms
    if not L.can_tune(p, t, L.zones(p)) then
      return "Check the production limits on the robot inserters."
    end
    L.remember(t.entity, arms, t.construction, t.logistic)
    return "Verified the new automatic robot production limits."
  end
  if w.load or w.edit then
    local t = w.load or w.edit
    if walk(c, t.pos) then
      return
    end
    if not R.current(p, o) then
      return "The reviewed equipment changed. I left its settings alone."
    end
    if w.load then
      if w.feed then
        local remaining = outstanding(w.feed, math.max(0, feeding(p, w.feed, L.zones(p))))
        for k, n in pairs(t.seed) do
          t.seed[k] = remaining[k] and math.min(n, remaining[k]) or nil
        end
        if not next(t.seed) then
          return "Robot factory supplied. I kept the extra parts."
        end
      end
      if not transfer(c, t.entity, t.seed) then
        return "Check free robot slots and supplies."
      end
      if w.feed then
        return "Delivered components to the robot factory."
      end
      return "Loaded the reviewed robots into your network."
    end
    local sections = t.entity.get_logistic_sections()
    local sec = t.section and sections.get_section(t.section) or sections.add_section()
    if not sec then
      return "Cannot add a request section."
    end
    local i = t.index or 1
    sec.set_slot(
      i,
      { value = { type = "item", name = t.item, quality = "normal", comparator = "=" }, min = t.count }
    )
    local set = sec.get_slot(i)
    if not set or not set.value or set.value.name ~= t.item or set.min ~= t.count then
      return "Request could not be verified."
    end
    w.edit = nil
  end
  w.check = w.check or game.tick
  if game.tick - w.check < 60 or (w.retry and game.tick < w.retry) then
    return
  end
  w.retry = game.tick + 60
  o.stage = "verifying"
  local ok, net = complete(p, w)
  if not ok then
    if game.tick - w.check > 3600 then
      return "Construction finished, verification failed. " .. net
    end
    return
  end
  if w.factory then
    local f = w.factory
    if not f.saved then
      local arms = {}
      for _, row in ipairs(w.rows) do
        if row.gate then
          arms[#arms + 1] =
            { entity = row.entity, pos = row.position, signal = row.gate.signal, count = row.gate.count }
        end
      end
      local port = f.port.entity
      local test = { entity = port, arms = arms, construction = f.construction, logistic = f.logistic }
      if not L.can_tune(p, test, L.zones(p)) then
        return "Check robot output arm settings."
      end
      local feeds = {}
      for _, r in ipairs(w.rows) do
        local feed = r.feed
        if feed then
          feeds[#feeds + 1] = {
            port = port.unit_number,
            entity = r.entity,
            pos = r.position,
            recipe = feed.machine.recipe,
            machine = feed.machine.entity,
            input = feed.input.entity,
            parts = feed.parts,
          }
        end
      end
      L.remember(port, arms, f.construction, f.logistic, feeds)
      f.saved = true
    end
    if net.all_logistic_robots < f.logistic or net.all_construction_robots < f.construction then
      if not f.notified then
        say("Robot factory powered. Checking the first robots and network totals.")
        f.notified = true
      end
      if
        game.tick - w.check < 1800 and net.all_logistic_robots + net.all_construction_robots <= (w.initial or 0)
      then
        return
      end
      return ("Robot factory connected. %d logistics, %d construction robots now. Targets %d and %d. Check frame and circuit supplies."):format(
        net.all_logistic_robots,
        net.all_construction_robots,
        f.logistic,
        f.construction
      )
    end
    return "Robot production targets reached. Automatic replacement is active."
  end
  if w.repower or w.chargers then
    return ("Verified robot network. Restored power to %d ports, added %d charging ports and checked %d coverage targets."):format(
      #(w.repower or {}),
      w.chargers or 0,
      #(w.goals or {})
    )
  end
  return ("Verified robot network coverage for %d sites. %d placements."):format(#(w.goals or {}), #w.rows)
end
return R
