-- A redesign is computed from specific owned machines, never a remote list of deletions.
-- Preserve the external connections. Limit a single changeover to a work cell the
-- engineer can reach from one spot, so no partly dismantled line waits on pathfinding.
local O = require("modules.opportunities")
local S = require("modules.materials")
local R = require("modules.line_routes")
local Scanner = require("modules.scanner")
local util = require("modules.util")
local D = {}
local tiers = {
  ["assembling-machine-1"] = "assembling-machine-2",
  ["assembling-machine-2"] = "assembling-machine-3",
  ["stone-furnace"] = "steel-furnace",
}
local allowed =
  { "assembling-machine-1", "assembling-machine-2", "assembling-machine-3", "stone-furnace", "steel-furnace" }
local function inside(zones, pos, half)
  for _, zone in ipairs(zones) do
    local b = zone.box
    if pos.x + half > b[1] and pos.y + half > b[2] and pos.x - half < b[3] and pos.y - half < b[4] then
      return true
    end
  end
  return false
end

local function owned(p, e)
  return e
    and e.valid
    and e.force == p.force
    and e.surface == p.surface
    and not e.to_be_deconstructed()
    and not e.to_be_upgraded()
end
local function normal(e)
  return e.quality.name == "normal" and e.health == e.max_health and e.active
end
local function upgrade(p, slot)
  local name = tiers[slot.name]
  local tech = name and p.force.recipes[name]
  if tech and tech.enabled and S.recipe(p.force, slot.item, name) then
    return name
  end
end
local function order(a, b)
  return a.unit_number < b.unit_number
end
local function inspect(p, e, zones)
  if
    not owned(p, e)
    or not normal(e)
    or not e.minable
    or (not tiers[e.name] and e.name ~= "assembling-machine-3" and e.name ~= "steel-furnace")
  then
    return
  end
  local burner = e.type == "furnace"
  local pos = e.position
  if
    inside(zones, pos, burner and 1 or 1.5) or (not burner and (e.recipe_locked or not e.electric_network_id))
  then
    return
  end
  local r, q = e.get_recipe()
  r = r or O.recipe(e)
  if not r or (q and q.name ~= "normal") or not S.simple(r.name) or r.energy <= 0 then
    return
  end
  local recipe, yield = S.recipe(p.force, r.name, e.name)
  if not recipe or #recipe.ingredients == 0 then
    return
  end
  local mods = e.get_module_inventory()
  if mods and not mods.is_empty() then
    return
  end
  if
    e.get_control_behavior() or math.abs(e.crafting_speed - e.prototype.get_crafting_speed("normal")) > 0.0001
  then
    return
  end
  for _, wire in pairs(e.get_wire_connectors(false)) do
    if wire.connection_count > 0 then
      return
    end
  end
  if not burner and next(e.get_beacons()) then
    return
  end
  if p.surface.count_entities_filtered({ position = pos, radius = 1.5, type = "item-request-proxy" }) > 0 then
    return
  end
  local arms = p.surface.find_entities_filtered({ position = pos, radius = 5, type = "inserter" })
  table.sort(arms, order)
  local ports = {}
  local n, m = 0, 0
  for _, arm in ipairs(arms) do
    local input = arm.drop_target == e
    if input or arm.pickup_target == e then
      if not owned(p, arm) then
        return
      end
      local endpoint
      if input then
        endpoint = arm.pickup_target
        n = n + 1
      else
        endpoint = arm.drop_target
        m = m + 1
      end
      if not owned(p, endpoint) or not endpoint.unit_number then
        return
      end
      ports[#ports + 1] = {
        arm = arm,
        endpoint = endpoint,
        input = input,
        d = arm.direction,
        ed = endpoint.direction,
        x = arm.position.x,
        y = arm.position.y,
        ex = endpoint.position.x,
        ey = endpoint.position.y,
      }
    end
  end
  if n == 0 or m == 0 then
    return
  end
  return {
    entity = e,
    x = pos.x,
    y = pos.y,
    name = e.name,
    d = e.direction,
    item = r.name,
    burner = burner,
    rate = yield / recipe.energy,
    seconds = recipe.energy,
    ports = ports,
  }
end
local function rate(slot, name)
  return slot.rate * prototypes.entity[name].get_crafting_speed("normal")
end
local function label(s)
  return ("(%g, %g)"):format(s.x, s.y)
end
local function entry(strategy, anchor)
  return {
    strategy = strategy,
    anchor = anchor.entity,
    old = { anchor },
    extra = {},
    pins = {},
    need = {},
    reused = {},
    spare = {},
  }
end

-- Optimize a direct-insertion chain by enumerating the two assignments. Score
-- final product per second limited by both recipes and the actual ingredient ratio.
local function balance(p, slot, zones)
  if slot.burner then
    return
  end
  local best
  for _, port in ipairs(slot.ports) do
    local e = port.endpoint
    if e.type == "assembling-machine" and e.name ~= slot.name and util.dist(e.position, slot) <= 6.1 then
      local other = inspect(p, e, zones)
      if
        other
        and other.item ~= slot.item
        and S.recipe(p.force, slot.item, other.name)
        and S.recipe(p.force, other.item, slot.name)
      then
        local first, last = slot, other
        if port.input then
          first, last = other, slot
        end
        local need
        for _, i in pairs(p.force.recipes[last.item].ingredients) do
          if i.name == first.item then
            need = i.amount
          end
        end
        -- Do not count the capacity of an upstream machine shared with another consumer.
        for _, a in ipairs(first.ports) do
          if not a.input and a.endpoint ~= last.entity then
            need = nil
          end
        end
        if need then
          local function output(u, v)
            return math.min(rate(first, u) / need * last.rate * last.seconds, rate(last, v))
          end
          local before, after = output(first.name, last.name), output(last.name, first.name)
          if after > before + 0.0001 and (not best or after / before > best.after / best.before) then
            local plan = entry("balance", slot)
            plan.old[2] = other
            plan.before, plan.after, plan.product = before, after, last.item
            plan.replace = { other.name, slot.name }
            best = plan
          end
        end
      end
    end
  end
  return best
end

-- Check every intervening tile. Never infer a common feed just from proximity.
local function spine(p, port, dx, dy, pins)
  local e = port.endpoint
  if e.type ~= "transport-belt" or (dx ~= 0 and dy ~= 0) then
    return
  end
  local d = e.direction
  if (dx ~= 0 and d ~= 4 and d ~= 12) or (dy ~= 0 and d ~= 0 and d ~= 8) then
    return
  end
  local n = math.abs(dx) + math.abs(dy)
  if n == 0 then
    return
  end
  for i = 1, n do
    local x, y = port.ex + i * dx / n, port.ey + i * dy / n
    local belt =
      p.surface.find_entities_filtered({ type = "transport-belt", position = { x, y }, force = p.force })[1]
    if not owned(p, belt) or belt.direction ~= d or belt.position.x ~= x or belt.position.y ~= y then
      return
    end
    pins[#pins + 1] = belt
  end
  return true
end
local function shared(p, a, b, pins)
  for _, u in ipairs(a.ports) do
    for _, v in ipairs(b.ports) do
      if u.input == v.input and u.endpoint.type == "transport-belt" and v.endpoint.type == "transport-belt" then
        local path = {}
        if spine(p, u, v.ex - u.ex, v.ey - u.ey, path) and path[#path] == v.endpoint then
          for _, belt in ipairs(path) do
            pins[#pins + 1] = belt
          end
          return true
        end
      end
    end
  end
end

local function bank(p, slot, zones)
  local next_name = upgrade(p, slot)
  if not next_name then
    return
  end
  local plan = entry("upgrade", slot)
  plan.replace = { next_name }
  local neighbours =
    p.surface.find_entities_filtered({ force = p.force, position = slot, radius = 7, name = allowed })
  table.sort(neighbours, function(a, b)
    local x, y = util.dist(a.position, slot), util.dist(b.position, slot)
    if x == y then
      return order(a, b)
    end
    return x < y
  end)
  for _, e in ipairs(neighbours) do
    if e ~= slot.entity and (e.position.x == slot.x or e.position.y == slot.y) then
      local other = inspect(p, e, zones)
      if
        other
        and other.item == slot.item
        and other.burner == slot.burner
        and upgrade(p, other)
        and shared(p, slot, other, plan.pins)
      then
        plan.old[#plan.old + 1] = other
        plan.replace[#plan.old] = upgrade(p, other)
        if #plan.old == 3 then
          break
        end
      end
    end
  end
  plan.before, plan.after, plan.product = 0, 0, slot.item
  for i, s in ipairs(plan.old) do
    plan.before = plan.before + rate(s, s.name)
    plan.after = plan.after + rate(s, plan.replace[i])
  end
  if plan.after > plan.before then
    return plan
  end
end

-- A vacant tile can still be the pickup/drop point of another inserter.
local function reserved(p, spec)
  for _, arm in
    pairs(p.surface.find_entities_filtered({ position = { spec.x, spec.y }, radius = 5, type = "inserter" }))
  do
    for _, pos in ipairs({ arm.pickup_position, arm.drop_position }) do
      if math.abs(pos.x - spec.x) < spec.half and math.abs(pos.y - spec.y) < spec.half then
        return true
      end
    end
  end
  return false
end

local function powered(p, info)
  for _, e in
    pairs(p.surface.find_entities_filtered({
      position = { info.x, info.y },
      radius = 20,
      type = "electric-pole",
      force = p.force,
    }))
  do
    local radius = e.prototype.get_supply_area_distance(e.quality)
    if
      radius
      and math.abs(info.x - e.position.x) < radius + info.half
      and math.abs(info.y - e.position.y) < radius + info.half
      and R.powered(e)
      and not e.to_be_deconstructed()
    then
      return e
    end
  end
end

-- Duplicate a proven belt-fed station in a free bay. Leave all original arms,
-- belts and output destinations in service and redeploy the recovered machine.
local function expand(p, slot, zones)
  local faster = upgrade(p, slot)
  if not faster or slot.burner then
    return
  end
  for _, port in ipairs(slot.ports) do
    local a = port.arm
    if
      port.endpoint.type ~= "transport-belt"
      or not normal(a)
      or (a.name ~= "inserter" and a.name ~= "fast-inserter")
      or a.inserter_stack_size_override ~= 0
      or a.get_control_behavior()
      or not p.force.recipes[a.name].enabled
    then
      return
    end
    for i = 1, a.filter_slot_count do
      if a.get_filter(i) then
        return
      end
    end
  end
  for distance = 3, 7 do
    for _, dir in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
      local dx, dy = dir[1] * distance, dir[2] * distance
      local plan = entry("expand", slot)
      local ok = true
      plan.extra[1] =
        { x = slot.x + dx, y = slot.y + dy, name = slot.name, d = slot.d, item = slot.item, half = 1.5 }
      for _, v in ipairs(slot.ports) do
        if not spine(p, v, dx, dy, plan.pins) then
          ok = false
          break
        end
        plan.extra[#plan.extra + 1] = {
          name = v.arm.name,
          x = v.x + dx,
          y = v.y + dy,
          d = v.d,
          half = 0.5,
          feed = plan.pins[#plan.pins],
          input = v.input,
        }
      end
      if ok then
        for _, spec in ipairs(plan.extra) do
          local pos = { x = spec.x, y = spec.y }
          local pole = powered(p, spec)
          if
            not pole
            or reserved(p, spec)
            or inside(zones, pos, spec.half)
            or not p.surface.can_place_entity({
              name = spec.name,
              position = pos,
              direction = spec.d,
              force = p.force,
              build_check_type = defines.build_check_type.manual,
            })
            or p.surface.count_entities_filtered({
                position = pos,
                radius = spec.half + 0.8,
                type = "entity-ghost",
              })
              > 0
          then
            ok = false
            break
          end
          plan.pins[#plan.pins + 1] = pole
        end
        if ok then
          plan.replace = { faster }
          plan.before, plan.product = rate(slot, slot.name), slot.item
          plan.after = plan.before + rate(slot, faster)
          return plan
        end
      end
    end
  end
end

-- Walk along the machine centres in either direction, checking the continuous
-- belt to the preceding station. Stop at a gap, a different recipe or a protected bay.
local function row(p, slot, zones)
  if not upgrade(p, slot) then
    return
  end
  local best
  for _, axis in ipairs({ { 1, 0 }, { 0, 1 } }) do
    local plan = entry("row", slot)
    for _, sign in ipairs({ -1, 1 }) do
      local prev = slot
      while #plan.old < 12 do
        local other
        for distance = slot.burner and 2 or 3, 7 do
          local x, y = prev.x + axis[1] * sign * distance, prev.y + axis[2] * sign * distance
          local e = p.surface.find_entities_filtered({ position = { x, y }, name = allowed, force = p.force })[1]
          if e and e.position.x == x and e.position.y == y then
            other = inspect(p, e, zones)
            break
          end
        end
        if
          not other
          or other.item ~= slot.item
          or other.burner ~= slot.burner
          or not upgrade(p, other)
          or not shared(p, prev, other, plan.pins)
        then
          break
        end
        table.insert(plan.old, sign < 0 and 1 or #plan.old + 1, other)
        prev = other
      end
    end
    if #plan.old > 1 and (not best or #plan.old > #best.old) then
      best = plan
    end
  end
  if not best then
    return
  end
  best.replace, best.before, best.after, best.product = {}, 0, 0, slot.item
  for i, s in ipairs(best.old) do
    best.replace[i] = upgrade(p, s)
    best.before = best.before + rate(s, s.name)
    best.after = best.after + rate(s, best.replace[i])
  end
  return best
end

local methods = { balance = balance, expand = expand, upgrade = bank, row = row }
local function make(p, slot, strategy, zones)
  if strategy then
    return methods[strategy](p, slot, zones)
  end
  return balance(p, slot, zones) or expand(p, slot, zones) or bank(p, slot, zones)
end

local function split_row(plan)
  local guard = {}
  for i, b in ipairs(plan.pins) do
    guard[i] = { entity = b, x = b.position.x, y = b.position.y, d = b.direction }
  end
  local sections, part = {}
  for i, s in ipairs(plan.old) do
    if not part or #part.old >= 3 or util.dist(part.old[1], s) > 7 then
      part = entry("section", s)
      part.guard, part.old, part.replace = guard, {}, {}
      part.before, part.after, part.product, part.capacity = 0, 0, plan.product, plan.capacity
      sections[#sections + 1] = part
    end
    part.old[#part.old + 1] = s
    part.replace[#part.replace + 1] = plan.replace[i]
    part.before = part.before + rate(s, s.name)
    part.after = part.after + rate(s, plan.replace[i])
  end
  return sections
end

local function bill(plan)
  local recover, required = {}, {}
  local function add(t, k)
    t[k] = (t[k] or 0) + 1
  end
  local text = {}
  for i, s in ipairs(plan.old) do
    add(recover, s.name)
    add(required, plan.replace[i])
    text[#text + 1] = ("%s %s at %s to %s"):format(s.item, s.name, label(s), plan.replace[i])
  end
  for _, e in ipairs(plan.extra) do
    add(required, e.name)
  end
  for name, n in pairs(recover) do
    local reused = math.min(n, required[name] or 0)
    if reused > 0 then
      plan.reused[name] = reused
    end
    if reused < n then
      plan.spare[name] = n - reused
    end
    required[name] = (required[name] or 0) - reused
  end
  for name, n in pairs(required) do
    if n > 0 then
      plan.need[name] = n
    end
  end
  if plan.strategy == "row" then
    -- A later removal cannot pay for an earlier placement.
    plan.sections = split_row(plan)
    plan.need, plan.reused, plan.spare = {}, {}, {}
    for _, part in ipairs(plan.sections) do
      bill(part)
      for k, n in pairs(part.reused) do
        plan.reused[k] = (plan.reused[k] or 0) + n
      end
      for k, n in pairs(part.need) do
        local available = plan.spare[k] or 0
        local used = math.min(available, n)
        if used > 0 then
          plan.reused[k] = (plan.reused[k] or 0) + used
          plan.spare[k] = available > used and available - used or nil
        end
        if n > used then
          plan.need[k] = (plan.need[k] or 0) + n - used
        end
      end
      for k, n in pairs(part.spare) do
        plan.spare[k] = (plan.spare[k] or 0) + n
      end
    end
  end
  local extra = plan.extra[1]
  if extra then
    text[#text + 1] = ("move the recovered %s to %s with %d new inserters on the same belts"):format(
      extra.name,
      label(extra),
      #plan.extra - 1
    )
  end
  plan.description = ("Redesign (%s). Dismantle and rebuild %s. Estimated %s capacity %.3g to %.3g/s (+%.0f%%), before belt and power limits. "):format(
    plan.strategy,
    table.concat(text, ", "),
    plan.product,
    plan.before,
    plan.after,
    100 * (plan.after / plan.before - 1)
  )
  if plan.sections then
    plan.description = plan.description
      .. ("%d sections. I will check output between sections. Completed sections remain if stopped. "):format(
        #plan.sections
      )
  end
  if next(plan.reused) then
    plan.description = plan.description .. "Reuse " .. S.list(plan.reused) .. ". "
  end
  if next(plan.spare) then
    plan.description = plan.description .. "Keep " .. S.list(plan.spare) .. " in my backpack. "
  end
  if next(plan.need) then
    plan.description = plan.description .. "Bring " .. S.list(plan.need) .. ". "
  end
  plan.description = plan.description
    .. (
      plan.capacity and "Capacity only. Proceed even at low output. "
      or "Skip if measured output is below 60% of existing capacity. "
    )
  plan.description = plan.description
    .. "Brief outage. Some work in progress or burning fuel may be lost. I will check fresh production."
  return plan
end

function D.choose(p, a)
  if a.surface and a.surface ~= p.surface.index then
    return nil, "surface"
  end
  if (a.strategy and not methods[a.strategy]) or (a.item and not S.simple(a.item)) or a.mode or a.entities then
    return nil, "item"
  end
  local zones = Scanner.read_map_tags({ surface = p.surface.name }).no_ai
  local choices = {}
  if a.x ~= nil or a.y ~= nil then
    local target = O.at(p, a.x, a.y)
    if not target or a.distant then
      return nil, "redesign"
    end
    choices = { target }
  else
    for _, e in pairs(p.surface.find_entities_filtered({ force = p.force, name = allowed })) do
      local r = O.recipe(e)
      if r and (not a.item or r.name == a.item) and (not a.distant or util.dist(e.position, p.position) > 48) then
        choices[#choices + 1] = e
      end
    end
    table.sort(choices, function(x, y)
      local d, f = util.dist(p.position, x.position), util.dist(p.position, y.position)
      if d == f then
        return order(x, y)
      end
      return d < f
    end)
  end
  local best, score
  for i = 1, math.min(#choices, 64) do
    local s = inspect(p, choices[i], zones)
    if s then
      local candidate = make(p, s, a.strategy, zones)
      -- A player may point at the cable assembler while asking for its
      -- downstream circuits. Match either end of this exact connected pair.
      if candidate and (not a.item or a.item == s.item or a.item == candidate.product) then
        local rank = ({ balance = 30, expand = 20, upgrade = 10, row = 10 })[candidate.strategy]
          + candidate.after / candidate.before
        if s.entity.status == defines.entity_status.working then
          rank = rank + 25
        end
        if #candidate.old > 1 and candidate.strategy == "upgrade" then
          rank = rank + 1
        end
        if not best or rank > score then
          best, score = candidate, rank
          if candidate.strategy == "row" then
            break
          end
        end
      end
    end
  end
  if best then
    best.capacity = a.capacity == true
    return bill(best)
  end
  return nil, "redesign"
end

-- Recompute the same strategy against the same physical anchor and compare
-- identity as well as coordinates. Never redirect a reviewed job to a new line.
function D.valid(p, plan)
  if not plan.anchor.valid then
    return false
  end
  local zones = Scanner.read_map_tags({ surface = p.surface.name }).no_ai
  local fresh
  if plan.strategy == "section" then
    -- Previous sections have new identities. Check this exact group plus
    -- the original belt path, without selecting a new target.
    for _, pin in ipairs(plan.guard) do
      local b = pin.entity
      if not owned(p, b) or b.position.x ~= pin.x or b.position.y ~= pin.y or b.direction ~= pin.d then
        return false
      end
    end
    fresh = { old = {}, replace = {}, extra = {}, pins = {} }
    for i, s in ipairs(plan.old) do
      local now = inspect(p, s.entity, zones)
      if not now then
        return false
      end
      fresh.old[i], fresh.replace[i] = now, upgrade(p, now)
    end
  else
    local slot = inspect(p, plan.anchor, zones)
    fresh = slot and make(p, slot, plan.strategy, zones)
  end
  if not fresh or #fresh.old ~= #plan.old or #fresh.extra ~= #plan.extra or #fresh.pins ~= #plan.pins then
    return false
  end
  for i, s in ipairs(plan.old) do
    local now = fresh.old[i]
    if
      s.entity ~= now.entity
      or s.x ~= now.x
      or s.y ~= now.y
      or s.d ~= now.d
      or s.item ~= now.item
      or s.name ~= now.name
      or plan.replace[i] ~= fresh.replace[i]
      or #s.ports ~= #now.ports
    then
      return false
    end
    for j, a in ipairs(s.ports) do
      local b = now.ports[j]
      for k, v in pairs(a) do
        if v ~= b[k] then
          return false
        end
      end
    end
  end
  for i, e in ipairs(plan.extra) do
    for k, v in pairs(e) do
      if fresh.extra[i][k] ~= v then
        return false
      end
    end
  end
  for i, b in ipairs(plan.pins) do
    if fresh.pins[i] ~= b then
      return false
    end
  end
  return true
end
return D
