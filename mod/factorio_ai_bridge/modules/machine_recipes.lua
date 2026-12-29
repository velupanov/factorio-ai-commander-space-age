-- Recipe selection uses the real machine categories. Ingredient expansion for
-- handcrafting has different requirements and belongs in materials.lua.
local A = require("modules.agent_controller")
local F = require("modules.factory_state")
local L = require("modules.robot_sites")
local util = require("modules.util")
local R = {}

function R.check(force, name, machine)
  local r, proto = force.recipes[name], prototypes.entity[machine]
  if not r then
    return "recipe_unknown"
  end
  if not proto or proto.type ~= "assembling-machine" or proto.fixed_recipe then
    return "recipe_fixed"
  end
  local cats = proto.crafting_categories or {}
  for k, v in pairs(util.recipe_categories(prototypes.recipe[name])) do
    if cats[type(k) == "string" and k or v] then
      return nil
    end
  end
  return "recipe_machine"
end

local function materials(items)
  local out = {}
  for _, v in pairs(items) do
    out[#out + 1] = {
      name = v.name,
      type = v.type,
      amount = v.amount,
      min = v.amount_min,
      max = v.amount_max,
      probability = v.probability,
    }
  end
  return out
end
local function produces(r, product)
  if not product then
    return true
  end
  for _, v in pairs(r.products) do
    if v.name == product then
      return true
    end
  end
end
function R.catalog(p, a)
  local machines, names = {}, {}
  if a.machine then
    local proto = prototypes.entity[a.machine]
    if not proto then
      return { error = "machine_unknown" }
    end
    if proto.type ~= "assembling-machine" or proto.fixed_recipe then
      return { error = "recipe_fixed", fixed = proto.fixed_recipe and proto.fixed_recipe.name }
    end
    machines[1] = a.machine
  else
    for name, e in pairs(prototypes.entity) do
      if e.type == "assembling-machine" and not e.fixed_recipe and util.item_to_place(name) then
        machines[#machines + 1] = name
      end
    end
    table.sort(machines)
  end
  for name, r in pairs(p.force.recipes) do
    if
      (not a.query or name:find(a.query, 1, true))
      and produces(r, a.product)
      and (not a.machine or not R.check(p.force, name, a.machine))
    then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  local start = a.offset or 0
  local out = { total = #names, rows = {} }
  for i = start + 1, math.min(start + 24, #names) do
    local name = names[i]
    local r, valid = p.force.recipes[name], {}
    for _, m in ipairs(machines) do
      if not R.check(p.force, name, m) then
        valid[#valid + 1] = m
      end
    end
    out.rows[#out.rows + 1] = {
      name = name,
      enabled = r.enabled,
      hidden = r.hidden,
      machines = valid,
      ingredients = materials(r.ingredients),
      products = materials(r.products),
    }
  end
  if start + 24 < #names then
    out.next_offset = start + 24
  end
  return out
end

local function selected(e)
  local r, q = e.get_recipe()
  return r and r.name or "", q and q.name or "normal"
end
local function blocked(e)
  if e.recipe_locked then
    return "recipe_fixed"
  end
  local control = e.get_control_behavior()
  if control and control.circuit_set_recipe then
    return "recipe_controlled"
  end
  if e.is_crafting() or e.crafting_progress > 0 then
    return "recipe_busy"
  end
  for _, idx in ipairs({
    defines.inventory.crafter_input,
    defines.inventory.crafter_output,
    defines.inventory.crafter_modules,
  }) do
    local inv = e.get_inventory(idx)
    if inv and not inv.is_empty() then
      return "recipe_stock"
    end
  end
  if e.item_request_proxy then
    return "recipe_stock"
  end
  if next(e.get_fluid_contents()) then
    return "recipe_fluids"
  end
end
local function target(p, a)
  if
    type(a.x) ~= "number"
    or type(a.y) ~= "number"
    or type(a.id) ~= "number"
    or type(a.ghost) ~= "boolean"
    or type(a.recipe) ~= "string"
    or math.abs(a.x) >= 1000000
    or math.abs(a.y) >= 1000000
  then
    return nil, "recipe_target"
  end
  for _, e in
    pairs(p.surface.find_entities_filtered({
      position = { a.x, a.y },
      radius = 0.25,
      force = p.force,
      type = a.ghost and "entity-ghost" or "assembling-machine",
    }))
  do
    if e.unit_number == a.id and e.position.x == a.x and e.position.y == a.y then
      local name = a.ghost and e.ghost_name or e.name
      local why = R.check(p.force, a.recipe, name)
      if why then
        return nil, why
      end
      if not L.allowed(p, e, L.zones(p)) then
        return nil, "recipe_target"
      end
      if a.ghost then
        local cb = e.get_control_behavior()
        if cb and cb.circuit_set_recipe then
          return nil, "recipe_controlled"
        end
        if next(e.item_requests or {}) then
          return nil, "recipe_stock"
        end
      else
        if not p.force.recipes[a.recipe].enabled then
          return nil, "recipe_locked"
        end
        local err = blocked(e)
        if err then
          return nil, err
        end
      end
      local old, quality = selected(e)
      return {
        entity = e,
        id = a.id,
        position = e.position,
        direction = e.direction,
        machine = name,
        previous = old,
        quality = quality,
        recipe = a.recipe,
      }
    end
  end
  return nil, "recipe_target"
end

local function set(t)
  local e = t.entity
  local ok = pcall(function()
    e.set_recipe(t.recipe, t.quality)
  end)
  local r, q = selected(e)
  if ok and r == t.recipe and q == t.quality then
    return true
  end
  if r ~= t.previous or q ~= t.quality then
    pcall(function()
      e.set_recipe(t.previous ~= "" and t.previous or nil, t.quality)
    end)
  end
  return false
end

function R.ghost(p, a)
  local t, why = target(p, a)
  if not t then
    return { error = why }
  end
  if not set(t) then
    return { error = "recipe_rejected" }
  end
  return {
    started = true,
    ghost = true,
    recipe = t.recipe,
    x = a.x,
    y = a.y,
    enabled = p.force.recipes[t.recipe].enabled,
  },
    ("Set %s on the %s ghost at (%g, %g)."):format(t.recipe, t.machine, a.x, a.y)
end
function R.prepare(p, a)
  if a.ghost ~= false then
    return nil, { error = "recipe_target" }
  end
  local t, why = target(p, a)
  if not t then
    return nil, { error = why }
  end
  local o = {
    action = "set_recipe",
    recipe_change = t,
    need = {},
    surface = p.surface.name,
    review = true,
    center = t.position,
  }
  o.description = ("Change %s at (%g, %g) from %s to %s."):format(
    t.machine,
    a.x,
    a.y,
    t.previous ~= "" and t.previous or "no recipe",
    t.recipe
  )
  return o, { x = a.x, y = a.y, recipe = t.recipe, requires_review = true, review_reasons = { "change_recipe" } }
end
function R.current(p, o)
  local t = o.recipe_change
  local e = t.entity
  if
    not L.allowed(p, e, L.zones(p))
    or e.type ~= "assembling-machine"
    or e.unit_number ~= t.id
    or e.name ~= t.machine
    or e.direction ~= t.direction
    or util.dist(t.position, e.position) > 0.01
    or R.check(p.force, t.recipe, t.machine)
    or not p.force.recipes[t.recipe].enabled
    or blocked(e)
  then
    return false
  end
  local r, q = selected(e)
  return r == t.previous and q == t.quality
end
function R.step(p, c, o)
  local t = o.recipe_change
  if not R.current(p, o) then
    return "Machine changed or in use. Stopped before editing the recipe."
  end
  if util.dist(c.position, t.position) > 4 then
    o.stage = "positioning"
    A.enqueue("main", { kind = "goto", mate = true, journey = true, position = t.position, radius = 3 })
    return
  end
  if not set(t) then
    return "Machine did not accept " .. t.recipe .. ". Check fluid ports and configuration."
  end
  F.changed(t.entity)
  return ("Set and verified %s at (%g, %g)."):format(t.recipe, t.position.x, t.position.y)
end
return R
