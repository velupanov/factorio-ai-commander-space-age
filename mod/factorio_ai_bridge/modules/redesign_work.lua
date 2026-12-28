-- The character gathers all net parts before any outage. The changeover itself
-- is synchronous so a stop, save, walking failure or vanished supplier cannot
-- interrupt the interval between removing and replacing a machine.
local D = require("modules.redesign_plan")
local O = require("modules.opportunities")
local A = require("modules.agent_controller")
local B = require("modules.builder")
local S = require("modules.materials")
local util = require("modules.util")
local W = {}

local function near(plan, pos, reach)
  for _, list in ipairs({ plan.old, plan.extra }) do
    for _, s in ipairs(list) do
      if
        util.dist(pos, s) > reach
        or (
          math.abs(pos.x - s.x) < (s.half or (s.burner and 1 or 1.5)) + 0.25
          and math.abs(pos.y - s.y) < (s.half or (s.burner and 1 or 1.5)) + 0.25
        )
      then
        return false
      end
    end
  end
  return true
end
local function stand(c, plan)
  local base = plan.old[1]
  local best, cost
  for x = -9, 9 do
    for y = -9, 9 do
      local pos = { x = base.x + x, y = base.y + y }
      local d = util.dist(c.position, pos)
      if
        (not best or d < cost)
        and near(plan, pos, c.reach_distance - 1)
        and c.surface.can_place_entity({ name = c.name, position = pos, force = c.force })
      then
        best, cost = pos, d
      end
    end
  end
  return best
end

local function stack(n, count)
  return { name = n, quality = "normal", count = count }
end

-- Keep normal inventory buffers with their original recipe/position. Anything
-- rejected by the new machine stays in the engineer's backpack.
local function inventory(e, key)
  if key == "fuel" then
    return e.get_fuel_inventory()
  end
  if key == "out" then
    return e.get_output_inventory()
  end
  return e.get_inventory(defines.inventory.crafter_input)
end
local function capture(e)
  local buffer = {}
  for _, key in ipairs({ "fuel", "in", "out" }) do
    local inv = inventory(e, key)
    if inv then
      for _, item in pairs(inv.get_contents()) do
        if item.quality ~= "normal" or not S.simple(item.name) then
          return
        end
        buffer[#buffer + 1] = { key = key, name = item.name, count = item.count }
      end
    end
  end
  return buffer
end

local function refill(inv, e, buffer)
  for _, v in ipairs(buffer) do
    local dst = inventory(e, v.key)
    if dst then
      local take = inv.remove(stack(v.name, v.count))
      if take > 0 then
        local ok, used = pcall(function()
          return dst.insert(stack(v.name, take))
        end)
        if not ok then
          used = 0
        end
        if take > used then
          inv.insert(stack(v.name, take - used))
        end
      end
    end
  end
end

local function mine(c, e)
  local id, name, pos, index = e.unit_number, e.name, e.position, e.surface.index
  if not c.mine_entity(e, false) or e.valid then
    return false
  end
  B.forget_info(id, name, pos, index)
  return true
end

local function place(c, s, name, created)
  local pos = { x = s.x, y = s.y }
  local inv = c.get_main_inventory()
  if
    not c.surface.can_place_entity({
      name = name,
      position = pos,
      direction = s.d,
      force = c.force,
      build_check_type = defines.build_check_type.manual,
    }) or inv.remove(stack(name, 1)) ~= 1
  then
    return
  end
  local ok, e = pcall(function()
    return c.surface.create_entity({
      name = name,
      position = pos,
      direction = s.d,
      force = c.force,
      recipe = not s.burner and s.item or nil,
      create_build_effect_smoke = false,
      move_stuck_players = false,
      raise_built = true,
    })
  end)
  if not ok or not e then
    inv.insert(stack(name, 1))
    return
  end
  if not e.valid then
    return
  end
  created[#created + 1] = e
  if s.item and not s.burner then
    local r = e.get_recipe()
    if not r or r.name ~= s.item then
      return
    end
  end
  return e
end

local function replace(c, plan)
  local inv = c.get_main_inventory()
  local original, created, removed, buffers = {}, {}, {}, {}
  for name, n in pairs(plan.need) do
    if S.amount(inv, name) < n then
      return nil, "Parts changed before dismantling. No changes made."
    end
  end
  for i, s in ipairs(plan.old) do
    buffers[i] = capture(s.entity)
    if not buffers[i] then
      return nil, "Unsupported machine inventory. No changes made."
    end
    original[i] = B.is_ai_built(s.entity)
  end
  -- Pay for the new machines and inserters with real stacks, including the
  -- ones just mined. No forced mining, free buildings, or area-based removal.
  -- Keep room for the original buildings, buffers and possible returned
  -- ingredients before taking anything down. mine_entity still refuses overflow.
  local reserve = #plan.old
  for i, s in ipairs(plan.old) do
    reserve = reserve + #buffers[i] + #c.force.recipes[s.item].ingredients
  end
  if inv.count_empty_stacks(false, false) < reserve then
    return nil, "Not enough backpack room for recovered machines and items. No machines removed in this section."
  end
  local function rebuild()
    for i, s in ipairs(plan.old) do
      if not mine(c, s.entity) then
        return
      end
      removed[i] = true
    end
    local machines = {}
    for i, s in ipairs(plan.old) do
      local e = place(c, s, plan.replace[i], created)
      if not e then
        return
      end
      machines[i] = { entity = e, item = s.item, before = e.products_finished }
      if original[i] then
        B.register_ai_built(e)
      end
    end
    for _, spec in ipairs(plan.extra) do
      local e = place(c, spec, spec.name, created)
      if not e then
        return
      end
      if spec.item then
        machines[#machines + 1] = { entity = e, item = spec.item, before = e.products_finished }
      end
      B.register_ai_built(e)
    end
    return machines
  end
  local ok, machines = pcall(rebuild)
  if not ok or not machines then
    local complete = true
    for i = #created, 1, -1 do
      local e = created[i]
      if not e.valid or not mine(c, e) then
        complete = false
      end
    end
    for i, s in ipairs(plan.old) do
      if removed[i] then
        local back = place(c, s, s.name, {})
        if back then
          refill(inv, back, buffers[i])
          if original[i] then
            B.register_ai_built(back)
          end
        else
          complete = false
        end
      end
    end
    return nil,
      complete
          and "Rebuild stopped. Original machine layout retained or restored. Check my backpack for recovered items."
        or "Rebuild interrupted. I could not restore every machine. Check the reviewed positions and my backpack."
  end
  for i, buffer in ipairs(buffers) do
    refill(inv, machines[i].entity, buffer)
  end
  return machines
end

local function observed(list, product)
  local total = 0
  for _, s in ipairs(list) do
    if s.item == product then
      total = total + s.entity.products_finished
    end
  end
  return total
end

function W.begin(o)
  local window = 1200
  for _, s in ipairs(o.refit.old) do
    local cycle = s.seconds / s.entity.crafting_speed
    window = math.max(window, math.ceil(cycle * 3 * 60 / 15) * 15)
  end
  o.window = math.min(7200, window)
  o.samples = {}
  o.measure_start = game.tick
end
function W.sample(o)
  if o.rebuilt then
    return
  end
  for _, s in ipairs(o.refit.old) do
    if not s.entity.valid then
      return
    end
  end
  local t = game.tick
  if o.last_sample and t - o.last_sample > 15 then
    o.samples = {}
    o.measure_start = t
  end
  o.last_sample = t
  o.samples[t] = observed(o.refit.old, o.refit.product)
  o.samples[t - o.window - 15] = nil
end
local function speed(plan, batches, ticks)
  for _, s in ipairs(plan.old) do
    if s.item == plan.product then
      return batches * s.rate * s.seconds * 60 / math.max(1, ticks)
    end
  end
end

local function section(o, i, say)
  o.index, o.refit = i, o.sections[i]
  local first = o.refit.old[1]
  o.center = { x = first.x, y = first.y }
  o.site = o.refit.anchor
  o.rebuilt, o.prior, o.actual, o.verified, o.test_start = nil, nil, nil, nil, nil
  o.post_start, o.baseline, o.last_sample, o.check_issue, o.notified = nil, nil, nil, nil, nil
  o.stage = "preparing"
  W.begin(o)
  say(
    ("Section %d of %d. Checking %d machine(s) at (%g, %g)."):format(
      i,
      #o.sections,
      #o.refit.old,
      first.x,
      first.y
    )
  )
end

local function verify(o)
  local plan = o.refit
  local elapsed = game.tick - o.test_start
  local count = 0
  for _, s in ipairs(o.rebuilt) do
    local e = s.entity
    if not e.valid or e.force ~= o.refit_force then
      return "The rebuilt machine changed. Output verification stopped."
    end
    local r = O.recipe(e)
    if r and r.name ~= s.item then
      return "A rebuilt machine changed recipe. Check the line."
    end
    if e.products_finished > s.before and r and r.name == s.item then
      count = count + 1
    end
  end
  o.verified = count
  -- Let the new machines start, then compare equal observation windows.
  if elapsed >= 300 and not o.post_start then
    o.post_start = game.tick
    o.baseline = observed(o.rebuilt, plan.product)
  end
  if o.post_start and game.tick - o.post_start >= o.window and not o.actual then
    local batches = observed(o.rebuilt, plan.product) - o.baseline
    o.actual = speed(plan, batches, game.tick - o.post_start)
  end
  if elapsed >= 1800 and count < #o.rebuilt and not o.notified then
    o.notified = true
    o.check_issue = ("Only %d of %d machines running. Checking inputs, power and output space."):format(
      count,
      #o.rebuilt
    )
  elseif count == #o.rebuilt then
    o.check_issue = nil
  end
  if count == #o.rebuilt and o.actual then
    local outcome = o.actual > o.prior and "Higher output in this sample."
      or "No measured gain. Check inputs, power and output space."
    local text = ("Verified fresh production on %d machine(s). %s measured %.3g/s before and %.3g/s after over %.0f seconds each. %s"):format(
      count,
      plan.product,
      o.prior,
      o.actual,
      o.window / 60,
      outcome
    )
    if next(plan.spare) then
      text = text .. " Recovered in my backpack: " .. S.list(plan.spare) .. "."
    end
    return text, o.actual > o.prior or plan.capacity
  end
  if elapsed >= 18000 then
    return ("Rebuilt the approved layout. Only %d of %d machines produced a fresh batch in five minutes. Check input, power and output space."):format(
      count,
      #o.rebuilt
    )
  end
end

-- Returns a completion/blocker message or nil while the task is active.
function W.advance(p, c, o, say)
  if o.rebuilt then
    local prev = o.check_issue
    local report, proceed = verify(o)
    if o.check_issue and not prev then
      say(o.check_issue)
    end
    if report and o.sections then
      if o.index < #o.sections then
        if not proceed then
          return report .. " Stopped before the next section."
        end
        say(report)
        if not D.valid(p, o.sections[o.index + 1]) then
          return "The next section changed. Stopped before dismantling it. Completed sections remain in place."
        end
        section(o, o.index + 1, say)
        return
      end
      report = ("Section %d of %d. "):format(o.index, #o.sections) .. report
    end
    return report
  end
  if o.refit.sections then
    if not D.valid(p, o.refit) then
      return "The reviewed row changed. No machines removed in this section."
    end
    o.sections = o.refit.sections
    section(o, 1, say)
  end
  local plan = o.refit
  if not D.valid(p, plan) then
    return "Redesign stopped. The reviewed machines or connections changed. No further dismantling."
  end
  if not near(plan, c.position, c.reach_distance - 0.1) then
    if o.stage == "positioning" then
      return "I could not reach every approved position. No machines removed in this section."
    end
    local spot = stand(c, plan)
    if not spot then
      return "No clear work position in reach of every machine. No machines removed in this section."
    end
    o.stage = "positioning"
    A.enqueue("main", { kind = "goto", mate = true, journey = true, position = spot, radius = 0.5 })
    return
  end
  if o.stage ~= "changeover" then
    if not o.samples[game.tick - o.window] then
      if o.stage ~= "monitoring" then
        say("Measuring existing production before any dismantling.")
      end
      o.stage = "monitoring"
      return
    end
    o.stage, o.change_start = "changeover", game.tick
    local speed = prototypes.entity[c.name].mining_speed or 0.5
    speed = math.max(0.01, speed * (1 + c.force.manual_mining_speed_modifier + c.character_mining_speed_modifier))
    o.change_ticks = 0
    for _, s in ipairs(plan.old) do
      o.change_ticks = o.change_ticks
        + math.ceil(60 * (s.entity.prototype.mineable_properties.mining_time or 1) / speed)
    end
    say("All required parts are here. Preparing the approved changeover.")
    return
  end
  if game.tick - o.change_start < o.change_ticks then
    return
  end
  local before = o.samples[game.tick - o.window]
  if not before then
    o.stage = "monitoring"
    return
  end
  o.prior = speed(plan, observed(plan.old, plan.product) - before, o.window)
  if not plan.capacity and o.prior < plan.before * 0.6 then
    return ("Skipped dismantling. %s made %.3g/s versus %.3g/s capacity. Check the supply, power and output first."):format(
      plan.product,
      o.prior,
      plan.before
    )
  end
  local machines, err = replace(c, plan)
  if not machines then
    return err
  end
  o.stage, o.test_start, o.rebuilt, o.refit_force = "verifying", game.tick, machines, p.force
  o.samples = nil
  say("Rebuilt the reviewed layout. Checking for fresh production from each machine.")
end
return W
