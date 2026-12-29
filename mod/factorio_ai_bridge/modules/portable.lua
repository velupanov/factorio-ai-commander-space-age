-- Portable workshop. Use normal items, a live grid, native recipe progress and
-- direct hand loading. Only pack the exact temporary machines from this job.
local S = require("modules.materials")
local A = require("modules.agent_controller")
local Q = require("modules.sourcing")
local Power = require("modules.line_routes")
local Factory = require("modules.factory_state")
local Scanner = require("modules.scanner")
local util = require("modules.util")
local W = {}
local modules = { "speed-module-3", "speed-module-2", "speed-module" }
local machines = { "assembling-machine-3", "assembling-machine-2", "assembling-machine-1" }
local function zones(p)
  return Scanner.read_map_tags({ surface = p.surface.name }).no_ai
end
local function enabled(p, name)
  local recipe = p.force.recipes[name]
  return recipe and recipe.enabled
end
function W.kit(p, c, o)
  local name = enabled(p, machines[2]) and machines[2] or machines[3]
  if not enabled(p, name) then
    return nil, { error = "locked" }
  end
  o.need = { [name] = 3 }
  if name == machines[2] and enabled(p, "speed-module") then
    o.need["speed-module"] = 6
  end
  o.description = "Prepare a portable workshop and keep it in my backpack. " .. S.list(o.need) .. "."
  local plan = S.plan(p, c, o)
  o.missing = plan.missing
  return o, { need = o.need, missing = o.missing, pickup = plan.pickup }
end
local function clear(p, pos, protected)
  local x, y = pos.x, pos.y
  for _, zone in pairs(protected) do
    local b = zone.box
    if x + 1.5 > b[1] and x - 1.5 < b[3] and y + 1.5 > b[2] and y - 1.5 < b[4] then
      return false
    end
  end
  for i = math.floor((x - 1.5) / 32), math.floor((x + 1.5) / 32) do
    for j = math.floor((y - 1.5) / 32), math.floor((y + 1.5) / 32) do
      if not p.force.is_chunk_charted(p.surface, { i, j }) then
        return false
      end
    end
  end
  return p.surface.count_entities_filtered({
    position = pos,
    radius = 4.5,
    type = {
      "inserter",
      "loader",
      "loader-1x1",
      "entity-ghost",
      "tile-ghost",
      "character-corpse",
      "item-request-proxy",
    },
    limit = 1,
  }) == 0
end
local function available(p, pos, name, protected)
  return clear(p, pos, protected)
    and p.surface.can_place_entity({
      name = name,
      position = pos,
      force = p.force,
      build_check_type = defines.build_check_type.manual,
    })
end
local function layout(p, c, name)
  local protected = zones(p)
  local poles = p.surface.find_entities_filtered({
    position = c.position,
    radius = 96,
    force = p.force,
    type = "electric-pole",
  })
  table.sort(poles, function(a, b)
    return util.dist(a.position, c.position) < util.dist(b.position, c.position)
  end)
  local best
  for i = 1, math.min(24, #poles) do
    local e = poles[i]
    if Power.powered(e) and not e.to_be_deconstructed() then
      local span = e.prototype.get_supply_area_distance(e.quality) + 1.4
      local spots = {}
      local x, y = math.floor(e.position.x) + 0.5, math.floor(e.position.y) + 0.5
      for _, off in ipairs({ { -3, -3 }, { 3, -3 }, { 3, 3 }, { -3, 3 }, { 0, -3 }, { 0, 3 }, { -3, 0 }, { 3, 0 } }) do
        local pos = { x = x + off[1], y = y + off[2] }
        if
          math.abs(pos.x - e.position.x) < span
          and math.abs(pos.y - e.position.y) < span
          and available(p, pos, name, protected)
        then
          spots[#spots + 1] = pos
          if not best or #spots > #best.sites then
            best = { sites = spots, pole = e }
          end
          if #spots == 3 then
            return { sites = spots, pole = e }
          end
        end
      end
    end
  end
  return best
end
local function eligible(p, task, name)
  if
    task.fixed
    or task.recipe:find("assembling-machine", 1, true)
    or task.recipe:find("speed-module", 1, true)
  then
    return
  end
  local r = S.recipe(p.force, task.recipe, name)
  return r and (task.assembly_only or r.energy * task.count >= 5) and r
end
function W.consider(p, c, o, plan, say)
  if
    not o.handcraft
    or o.fabricate
    or o.refit
    or o.bots
    or o.action == "kit"
    or o.action == "hand"
    or o.action == "recover"
    or storage.config.auto_craft == false
    or o.tools
  then
    return plan
  end
  if plan.searching then
    return plan
  end
  local original = plan
  local required = false
  if next(plan.missing) then
    for name in pairs(plan.missing) do
      if S.recipe(p.force, name, machines[3]) and not S.recipe(p.force, name, "character") then
        required = true
        break
      end
    end
    if not required then
      return plan
    end
    o.portable_machine = machines[3]
    local ok, expanded = pcall(S.plan, p, c, o)
    o.portable_machine = nil
    if not ok or expanded.searching or next(expanded.missing) then
      return original
    end
    plan = expanded
  end
  local worth = required
  for _, task in ipairs(plan.crafts) do
    if eligible(p, task, machines[3]) then
      worth = true
    end
  end
  -- A distant pickup can also lose to a workshop when making a long batch.
  for name, seconds in pairs(plan.compare) do
    local r, yield = S.recipe(p.force, name, machines[3])
    if
      r
      and seconds > 5
      and r.energy * math.ceil(((plan.pickup[name] or 0) + (plan.producing[name] or 0)) / yield) >= 5
    then
      worth = true
    end
  end
  if not worth then
    return original
  end
  local place = layout(p, c, machines[3])
  if not place then
    return original
  end
  local resources = S.supplies(p, c, { machines[1], machines[2], machines[3], modules[1], modules[2], modules[3] })
  local function have(n)
    return (resources.engineer[n] or 0) + (resources.chests[n] or 0)
  end
  local best, cost = original, required and math.huge or original.eta
  local travel = Q.trip(c, o.center, place.pole.position)
  local function try(name, size, mod, n)
    local goals = { [name] = size }
    if mod then
      goals[mod] = n
    end
    local effect = mod and prototypes.item[mod].module_effects.speed or 0
    local rate = prototypes.entity[name].get_crafting_speed("normal") * (1 + effect * n / size)
    local setup = travel + 1.5 + size * 1.25
    if setup >= cost or (not required and rate * size <= c.crafting_speed) then
      return
    end
    o.tools, o.portable_machine, o.portable_rate, o.portable_size = goals, name, rate, size
    local ok, trial = pcall(S.plan, p, c, o)
    o.tools, o.portable_machine, o.portable_rate, o.portable_size = nil, nil, nil, nil
    if not ok or next(trial.missing) or trial.searching or trial.locked then
      return
    end
    local usable = false
    for _, task in ipairs(trial.crafts) do
      if
        eligible(p, task, name)
        and (task.assembly_only or math.ceil(task.count / size) / rate < task.count / c.crafting_speed)
      then
        usable = true
      end
    end
    if usable and trial.eta + setup < cost then
      cost, best = trial.eta + setup, trial
      o.portable = { name = name, size = size, rate = rate, mod = mod, amount = n, goals = goals, place = place }
    end
  end
  for _, name in ipairs(machines) do
    for size = math.min(3, #place.sites), 1, -1 do
      if have(name) >= size or (name ~= machines[1] and enabled(p, name)) then
        try(name, size, nil, 0)
        local slots = size * (prototypes.entity[name].module_inventory_size or 0)
        if slots > 0 then
          for _, mod in ipairs(modules) do
            local n = math.min(slots, have(mod))
            if n > 0 then
              try(name, size, mod, n)
            end
          end
          if enabled(p, "speed-module") and have("speed-module") < slots then
            try(name, size, "speed-module", slots)
          end
        end
      end
    end
  end
  if o.portable then
    local k = o.portable
    o.tools, o.portable_machine, o.portable_rate, o.portable_size = k.goals, k.name, k.rate, k.size
    say(("Portable workshop. Get %s and run %d assembler(s)."):format(S.list(o.tools), k.size))
  end
  return best
end
function W.start(p, c, o, task, say)
  local kit = o.portable
  if not kit or not eligible(p, task, kit.name) then
    return
  end
  if
    not task.assembly_only
    and kit.rate
    and math.ceil(task.count / kit.size) / kit.rate >= task.count / c.crafting_speed
  then
    return
  end
  for item, n in pairs(o.tools) do
    if S.amount(c.get_main_inventory(), item) < n then
      return
    end
  end
  local r, yield = S.recipe(p.force, task.recipe, kit.name)
  for _, ing in ipairs(r.ingredients) do
    if S.amount(c.get_main_inventory(), ing.name) < ing.amount * task.count then
      return
    end
  end
  local w = {
    kit = kit,
    recipe = task.recipe,
    yield = yield,
    units = task.count,
    remaining = task.count,
    completed = 0,
    machines = {},
  }
  o.bench, o.stage = w, "deploying"
  say(("Setting up %d %s for %d runs of %s."):format(kit.size or 3, kit.name, w.units, w.recipe))
  return true
end
local function walk(c, pos)
  if util.dist(c.position, pos) <= math.min(6, c.reach_distance - 0.25) then
    return false
  end
  A.enqueue("main", { kind = "goto", mate = true, journey = true, position = pos, radius = 4 })
  return true
end
local function unchanged(p, w, m)
  local e = m.entity
  if
    not (
      e.valid
      and e.surface == p.surface
      and e.force == p.force
      and e.position.x == m.pos.x
      and e.position.y == m.pos.y
      and e.health == e.max_health
      and not e.to_be_deconstructed()
      and not e.to_be_upgraded()
      and clear(p, m.pos, zones(p))
    )
  then
    return false
  end
  local r, q = e.get_recipe()
  if not r or r.name ~= w.recipe or (q and q.name ~= "normal") or e.get_control_behavior() then
    return false
  end
  for _, wire in pairs(e.get_wire_connectors(false)) do
    if wire.connection_count > 0 then
      return false
    end
  end
  local inv = e.get_module_inventory()
  if inv and (inv.get_item_count() ~= m.mods or (m.mods > 0 and S.amount(inv, w.kit.mod) ~= m.mods)) then
    return false
  end
  return true
end
local function deploy(p, c, w, i)
  local kit = w.kit
  local spot = kit.place.sites[i]
  local inv = c.get_main_inventory()
  if not available(p, spot, kit.name, zones(p)) then
    return
  end
  local stack = { name = kit.name, count = 1, quality = "normal" }
  if inv.remove(stack) ~= 1 then
    return
  end
  local ok, e = pcall(function()
    return p.surface.create_entity({
      name = kit.name,
      position = spot,
      force = p.force,
      recipe = w.recipe,
      move_stuck_players = false,
      raise_built = true,
      create_build_effect_smoke = false,
    })
  end)
  if not ok or not e then
    inv.insert(stack)
    return
  end
  if not e.valid or not e.get_recipe() or e.get_recipe().name ~= w.recipe then
    return
  end
  local size = kit.size or 3
  local mods = math.floor((kit.amount + size - i) / size)
  if mods > 0 and S.transfer(inv, e.get_module_inventory(), kit.mod, mods) ~= mods then
    return
  end
  w.machines[i] = { entity = e, pos = spot, mods = mods, left = 0 }
  Factory.changed(e)
  return true
end
local function abandon(o, say, why)
  o.portable_rate, o.portable_size = nil, nil
  o.bench, o.tools, o.portable, o.portable_machine, o.stage = nil, nil, nil, nil, "preparing"
  say(why)
end
function W.step(p, c, o, say)
  local w = o.bench
  local kit = w.kit
  local inv = c.get_main_inventory()
  if o.stage == "deploying" then
    local i = #w.machines + 1
    if walk(c, kit.place.sites[i]) then
      return
    end
    if not Power.powered(kit.place.pole) or not deploy(p, c, w, i) then
      if i == 1 then
        abandon(o, say, "Workshop site occupied. Keeping my kit and replanning.")
        return
      end
      return "Workshop site changed. Placed machines remain on site."
    end
    if i == (kit.size or 3) then
      o.stage, w.progress = "parallel", game.tick
    end
    return
  end
  local r = p.force.recipes[w.recipe]
  for _, m in ipairs(w.machines) do
    if not m.packed and not unchanged(p, w, m) then
      return "Workshop changed. I left the machines and items on site."
    end
  end
  if o.stage == "packing_kit" then
    for _, m in ipairs(w.machines) do
      if not m.packed then
        local e = m.entity
        if walk(c, m.pos) then
          return
        end
        if not m.ready then
          m.ready = game.tick
            + math.ceil(60 * e.prototype.mineable_properties.mining_time / (c.prototype.mining_speed or 0.5))
          return
        end
        if game.tick < m.ready then
          return
        end
        if
          not e.get_inventory(defines.inventory.crafter_input).is_empty()
          or not e.get_output_inventory().is_empty()
          or e.is_crafting()
          or not c.mine_entity(e, false)
          or e.valid
        then
          return "Could not safely pack the workshop. Check items and inventory space."
        end
        m.packed = true
        return
      end
    end
    o.assessed = nil
    abandon(o, say, "Packed the workshop and modules. Rechecking the remaining orders.")
    return
  end
  local pending = false
  for i, m in ipairs(w.machines) do
    local e = m.entity
    local input = e.get_inventory(defines.inventory.crafter_input)
    local output = e.get_output_inventory()
    if m.left > 0 and not output.is_empty() then
      if walk(c, m.pos) then
        w.progress = game.tick
        return
      end
      local got = S.transfer(output, inv, w.recipe, m.left)
      if got > 0 then
        w.progress = game.tick
        m.left = m.left - got
        w.completed = w.completed + got
      end
    end
    if m.left == 0 and w.remaining > 0 and not e.is_crafting() and input.is_empty() and output.is_empty() then
      if walk(c, m.pos) then
        w.progress = game.tick
        return
      end
      local n = math.min(10, math.ceil(w.remaining / ((kit.size or 3) + 1 - i)))
      for _, ing in ipairs(r.ingredients) do
        n = math.min(
          n,
          math.floor(S.amount(inv, ing.name) / ing.amount),
          math.floor(prototypes.item[ing.name].stack_size / ing.amount)
        )
      end
      if n < 1 then
        return "Ingredients changed. Check the workshop."
      end
      for _, ing in ipairs(r.ingredients) do
        local count = n * ing.amount
        if S.transfer(inv, input, ing.name, count) ~= count then
          return "Check workshop inputs. I left supplies in place."
        end
      end
      w.remaining, m.left, w.progress = w.remaining - n, n * w.yield, game.tick
    end
    if m.left > 0 then
      pending = true
    end
  end
  if not pending and w.remaining == 0 then
    o.stage = "packing_kit"
  elseif game.tick - w.progress > 10800 then
    return "Workshop stalled. Check power, output and backpack space. Machines remain on site."
  end
end
return W
