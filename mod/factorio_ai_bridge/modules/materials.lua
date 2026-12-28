-- A bill of materials is a plan. Only step() and handover() move real items.
local util = require("modules.util")
local M = {}
local function spec(item)
  return { name = item, quality = "normal" }
end
local function amount(inv, item)
  return inv and inv.get_item_count(spec(item)) or 0
end
M.amount = amount

function M.simple(item)
  local pr = type(item) == "string" and prototypes.item[item]
  return pr and pr.type == "item" and not pr.spoil_result and not pr.place_as_equipment_result
end

function M.recipe(force, name, machine)
  local r = force.recipes[name]
  if not r or not r.enabled or #r.products ~= 1 or r.products[1].name ~= name then
    return
  end
  local product = r.products[1]
  if product.type ~= "item" or not product.amount or product.amount < 1 or (product.probability or 1) ~= 1 then
    return
  end
  for _, ingredient in pairs(r.ingredients) do
    if ingredient.type ~= "item" or not M.simple(ingredient.name) then
      return
    end
  end
  local cats = prototypes.entity[machine].crafting_categories or {}
  for k, v in pairs(util.recipe_categories(prototypes.recipe[name])) do
    if cats[type(k) == "string" and k or v] then
      return r, product.amount
    end
  end
end

local function inventory(e, source)
  if source == "collect" and e.type ~= "container" then
    return e.get_output_inventory()
  end
  if e.type == "logistic-container" then
    local mode = e.prototype.logistic_mode
    if mode ~= "passive-provider" and mode ~= "active-provider" and mode ~= "storage" then
      return
    end
  end
  return e.get_inventory(defines.inventory.chest)
end

local types = {
  fetch = { "container", "logistic-container" },
  belt = { "transport-belt" },
  collect = { "assembling-machine", "furnace", "mining-drill" },
}
local function nearby(p, order, source)
  local sites = p.surface.find_entities_filtered({
    position = order.center,
    radius = order.radius,
    force = p.force,
    type = types[source],
    limit = source == "belt" and 1024 or 256,
  })
  if source == "collect" then
    for id, e in pairs(storage.companion_outputs or {}) do
      if not e.valid then
        storage.companion_outputs[id] = nil
      elseif
        e.surface == p.surface
        and e.force == p.force
        and util.dist(e.position, order.center) <= order.radius
      then
        sites[#sites + 1] = e
      end
    end
  end
  local function distance(e)
    return util.dist(e.position, p.position)
  end
  table.sort(sites, function(l, r)
    local x, y = distance(l), distance(r)
    if x == y then
      return l.unit_number < r.unit_number
    end
    return x < y
  end)
  return sites
end

local function total(e, source, item)
  if source == "belt" then
    return amount(e.get_transport_line(1), item) + amount(e.get_transport_line(2), item)
  end
  return amount(inventory(e, source), item)
end

-- Reserve every item once, including intermediate products shared between recipes.
function M.plan(p, c, order)
  local inv = c and c.get_main_inventory()
  local sites = order.source and nearby(p, order, order.source) or {}
  local plan = { missing = {}, pickup = {}, crafts = {}, direct = {} }
  local stock, crates, path, nodes = {}, {}, {}, 0
  local function need(name, n, make)
    nodes = nodes + 1
    assert(nodes <= 512 and n <= 100000, "Bill is too large")
    if stock[name] == nil then
      stock[name] = amount(inv, name)
    end
    local take = math.min(n, stock[name])
    n, stock[name] = n - take, stock[name] - take
    if n == 0 then
      return
    end
    if order.source and M.simple(name) and not make then
      if not crates[name] then
        local count = 0
        for _, e in ipairs(sites) do
          count = count + total(e, order.source, name)
        end
        crates[name] = count
      end
      take = math.min(n, crates[name])
      if take > 0 then
        plan.pickup[name] = (plan.pickup[name] or 0) + take
        n, crates[name] = n - take, crates[name] - take
      end
    end
    if n <= 0 then
      return
    end
    local r, yield = M.recipe(p.force, name, "character")
    if r and order.handcraft and not path[name] then
      local count = math.ceil(n / yield)
      path[name] = true
      for _, ing in ipairs(r.ingredients) do
        need(ing.name, ing.amount * count)
      end
      path[name] = nil
      plan.crafts[#plan.crafts + 1] = { recipe = name, count = count }
      stock[name] = stock[name] + count * yield - n
    else
      plan.missing[name] = (plan.missing[name] or 0) + n
    end
  end
  for _, name in ipairs(util.sorted_keys(order.need)) do
    local gap = order.need[name] - amount(inv, name)
    if gap > 0 then
      plan.direct[name] = gap
    end
    need(name, order.need[name], order.action == "craft")
  end
  return plan
end

local function move(from, into, item, n, belt)
  if not from or not into or not M.simple(item) then
    return 0
  end
  local count = math.min(n, amount(from, item), into.get_insertable_count(spec(item)))
  if count <= 0 then
    return 0
  end
  local stack = { name = item, quality = "normal", count = count }
  local taken = belt and from.remove_item(stack) or from.remove(stack)
  if taken == 0 then
    return 0
  end
  stack.count = taken
  local placed = into.insert(stack)
  if placed < taken then
    stack.count = taken - placed
    if belt then
      from.insert_at_back(stack)
    else
      from.insert(stack)
    end
  end
  return placed
end

function M.supplies(p, c, items)
  local result = { engineer = {}, chests = {} }
  local sites = nearby(p, { center = p.position, radius = 48 }, "fetch")
  for _, item in ipairs(items) do
    if M.simple(item) then
      local count = 0
      for _, e in ipairs(sites) do
        count = count + total(e, "fetch", item)
      end
      result.chests[item] = count
      result.engineer[item] = amount(c and c.get_main_inventory(), item)
    end
  end
  return result
end

local function destination(e, action, item)
  if action == "refuel" then
    return e.get_fuel_inventory()
  end
  local r = e.get_recipe()
  if not r then
    return
  end
  for _, ing in ipairs(r.ingredients) do
    if ing.name == item and ing.type == "item" then
      return e.get_inventory(defines.inventory.crafter_input)
    end
  end
end

function M.consumer(p, t)
  local choice, distance
  for _, e in
    pairs(p.surface.find_entities_filtered({
      position = t.center,
      radius = t.radius,
      force = p.force,
      type = t.action == "refuel" and "boiler" or "assembling-machine",
      limit = 256,
    }))
  do
    local inv = destination(e, t.action, t.item)
    if inv and inv.can_insert({ name = t.item, count = 1 }) then
      local score = util.dist(p.position, e.position) + 100 * amount(inv, t.item)
      if not choice or score < distance then
        choice, distance = e, score
      end
    end
  end
  return choice
end

function M.deliver(a, t, go)
  local c, e = a.entity, t.destination
  if not e or not e.valid or c.surface ~= e.surface or c.force ~= e.force then
    return "failed", "destination lost"
  end
  if game.tick > t.deadline then
    return "failed", "timed out walking to destination"
  end
  if util.dist(c.position, e.position) > c.reach_distance - 0.5 then
    if go(a, t, e.position, math.max(1, c.reach_distance - 1)) == "failed" then
      return "failed", "destination unreachable"
    end
    return "running"
  end
  local inv = destination(e, t.action, t.item)
  if not inv then
    return "failed", "recipe changed"
  end
  local moved = move(c.get_main_inventory(), inv, t.item, t.count)
  if moved == 0 then
    return "failed", "destination is full"
  end
  a.mate_delivered = moved
  return "done"
end

function M.handover(p, c, item, count)
  if
    not (
      p.character
      and c
      and c.valid
      and c.surface == p.surface
      and c.force == p.force
      and util.dist(p.position, c.position) <= math.min(c.reach_distance, p.character.reach_distance)
    )
  then
    return 0
  end
  return move(p.get_main_inventory(), c.get_main_inventory(), item, count)
end

-- This runs inside the existing controller. Walk using its pathfinder, then check
-- reach and inventory again since belts, other inserters and chests can change.
function M.step(a, t, go)
  local c = a.entity
  local inv = c.get_main_inventory()
  local left = t.target - amount(inv, t.item)
  if left <= 0 then
    return "done"
  end
  if game.tick > t.deadline then
    return "failed", "timed out walking to supplies"
  end
  if inv.get_insertable_count(spec(t.item)) == 0 then
    return "failed", "backpack full"
  end
  local e = t.site
  if not e or not e.valid or c.surface ~= e.surface or e.force ~= c.force then
    t.site, t.walking = nil, nil
    for _, v in ipairs(nearby(c, t, t.source)) do
      if not t.skip[v.unit_number] and total(v, t.source, t.item) > 0 then
        e, t.site = v, v
        break
      end
    end
    if not t.site then
      if next(t.skip) then
        return "failed", "supplies inaccessible"
      end
      -- A belt segment can empty while we walk. Replan from the current counts.
      return "done"
    end
  end
  if util.dist(c.position, e.position) > c.reach_distance - 0.5 then
    if go(a, t, e.position, math.max(1, c.reach_distance - 1)) == "failed" then
      t.skip[e.unit_number], t.site = true, nil
    end
    return "running"
  end
  t.walking = nil
  if t.source == "belt" then
    for i = 1, 2 do
      left = left - move(e.get_transport_line(i), inv, t.item, left, true)
    end
  else
    left = left - move(inventory(e, t.source), inv, t.item, left)
  end
  t.site = nil
  return left <= 0 and "done" or "running"
end

function M.list(items)
  local names = {}
  for _, name in ipairs(util.sorted_keys(items)) do
    if items[name] > 0 then
      names[#names + 1] = items[name] .. " " .. name
    end
  end
  return table.concat(names, ", ")
end
return M
