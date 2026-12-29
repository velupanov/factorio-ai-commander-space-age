-- A bill of materials is a plan. Only step() and handover() move real items.
local util = require("modules.util")
local Scanner = require("modules.scanner")
local Factory = require("modules.factory_state")
local Q = require("modules.sourcing")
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
  local extra = pr and (pr.type == "module" or pr.type == "repair-tool")
    or item == "rail"
    or item == "locomotive"
    or item == "cargo-wagon"
    or item == "firearm-magazine"
    or item == "piercing-rounds-magazine"
    or item == "uranium-rounds-magazine"
  return pr and (pr.type == "item" or extra) and not pr.spoil_result and not pr.place_as_equipment_result
end

-- Carrying a stack need not make it safe to use as a recipe ingredient.
function M.carry(item)
  return type(item) == "string" and prototypes.item[item] ~= nil
end

function M.recipe(force, name, machine, include_locked)
  local r = force.recipes[name]
  if not r or (not r.enabled and not include_locked) or #r.products ~= 1 or r.products[1].name ~= name then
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
  if e.type == "character-corpse" then
    return e.get_inventory(defines.inventory.character_corpse)
  end
  if
    (source == "collect" and e.type ~= "container")
    or (
      source == "factory" and (e.type == "assembling-machine" or e.type == "furnace" or e.type == "mining-drill")
    )
  then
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

function M.chest(e)
  return inventory(e, "fetch")
end

local types = {
  factory = { "container", "logistic-container", "assembling-machine", "furnace", "transport-belt" },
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
    limit = source == "factory" and 4096 or source == "belt" and 1024 or 256,
  })
  if source then
    local zones = Scanner.read_map_tags({ surface = p.surface.name }).no_ai
    local eligible = {}
    for _, e in ipairs(sites) do
      local skip = not Factory.allowed(e)
        or e == order.exclude
        or (order.protect and order.protect[e.unit_number])
        or e == order.station
        or (order.skip_site and util.dist(e.position, order.skip_site) <= order.radius)
      for _, zone in ipairs(zones) do
        local b = zone.box
        if e.position.x >= b[1] and e.position.x < b[3] and e.position.y >= b[2] and e.position.y < b[4] then
          skip = true
          break
        end
      end
      if not skip then
        eligible[#eligible + 1] = e
      end
    end
    sites = eligible
  end
  if source == "collect" then
    for id, e in pairs(storage.companion_outputs or {}) do
      if not e.valid then
        storage.companion_outputs[id] = nil
      elseif
        e.surface == p.surface
        and e.force == p.force
        and util.dist(e.position, order.center) <= order.radius
        and Factory.allowed(e)
        and not Factory.protected(e, Scanner.read_map_tags({ surface = p.surface.name }).no_ai)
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
  if source == "belt" or e.type == "transport-belt" then
    if not M.simple(item) or prototypes.item[item].type == "item-with-entity-data" then
      return 0
    end
    return amount(e.get_transport_line(1), item) + amount(e.get_transport_line(2), item)
  end
  return amount(inventory(e, source), item)
end

local function unreachable(e, order)
  local until_tick = order.unreachable and order.unreachable[e.unit_number]
  return until_tick and game.tick < until_tick
end
local function available(e, order, item)
  if unreachable(e, order) then
    return 0
  end
  local keep = order.reserve and order.reserve[e.unit_number]
  return math.max(0, total(e, order.source, item) - (keep and keep[item] or 0))
end

-- Local sources keep priority. Look farther only for outstanding items.
-- Never use a second copy of a site already included at either end of a trip.
local function visible(e, order, zones)
  return e.valid
    and Factory.allowed(e)
    and not unreachable(e, order)
    and e ~= order.exclude
    and e ~= order.station
    and not (order.protect and order.protect[e.unit_number])
    and not (order.skip_site and util.dist(e.position, order.skip_site) <= order.radius)
    and not Factory.protected(e, zones)
end
local function farther(p, order, item, seen, origin)
  local list, scanning = Q.indexed(p, order.source, item)
  local picked, found, dist, example = 0, nil, nil, nil
  local zones = Scanner.read_map_tags({ surface = p.surface.name }).no_ai
  for _, e in ipairs(list) do
    if not seen[e.unit_number or e] and visible(e, order, zones) then
      local count = available(e, order, item)
      if count > 0 then
        local d = util.dist(origin, e.position)
        if not found or d < dist then
          found, dist = e, d
          example = { name = e.name, x = e.position.x, y = e.position.y, count = count }
        end
        picked = picked + count
      end
    end
  end
  return picked, found, scanning, example
end

-- An empty output slot may be between batches. Follow a live, normal
-- recipe for a bounded time. Never set or replace the producer's recipe.
local function active_batch(p, order, item, prices, n)
  if order.source ~= "factory" and order.source ~= "collect" then
    return
  end
  if order.batch_until and order.batch_until[item] and game.tick > order.batch_until[item] then
    return
  end
  local zones = Scanner.read_map_tags({ surface = p.surface.name }).no_ai
  local best, dist
  for _, e in ipairs(Factory.producers(p, item)) do
    if
      visible(e, order, zones)
      and e.surface == p.surface
      and e.force == p.force
      and e.is_crafting()
      and not (order.reserve and order.reserve[e.unit_number] and order.reserve[e.unit_number][item])
    then
      local r, q = e.get_recipe()
      if r and r.name == item and (not q or q.name == "normal") then
        local d = prices and Q.active_time(prices, e, item, n) or util.dist(e.position, order.center)
        if not best or d < dist then
          best, dist = e, d
        end
      end
    end
  end
  return best
end

-- Reserve every item once, including intermediate products shared between recipes.
-- Supply an idle machine configured for exactly this recipe. Never change
-- its recipe, inventory filters or settings. Prefer working lines above.
local function configured(p, order, name, prices, n)
  if not order.handcraft or order.source ~= "factory" or order.fabricate then
    return
  end
  local zones = Scanner.read_map_tags({ surface = p.surface.name }).no_ai
  local best, distance
  for _, e in ipairs(Factory.producers(p, name)) do
    if
      visible(e, order, zones)
      and e.type == "assembling-machine"
      and e.surface == p.surface
      and e.force == p.force
      and e.active
      and e.energy > 0
      and not e.is_crafting()
      and e.get_output_inventory().is_empty()
      and e.get_inventory(defines.inventory.crafter_input).is_empty()
    then
      local r, q = e.get_recipe()
      local d = util.dist(e.position, order.center)
      if prices and r and r.name == name then
        local _, yield = M.recipe(p.force, name, e.name)
        if yield then
          d = Q.station(prices, e, r, math.ceil(n / yield))
        end
      end
      if
        r
        and r.name == name
        and (not q or q.name == "normal")
        and (not best or d < distance)
        and M.recipe(p.force, name, e.name)
      then
        best, distance = e, d
      end
    end
  end
  return best
end

M.configured = configured
-- Expand each branch against the same stock ledger. Combine recipe runs only
-- after rounding yields and consuming the surplus left by the previous branch.
-- Order merged batches by dependencies, including those from a later branch.
local function batches(force, plan)
  local tasks, ordered, visiting, done = {}, {}, {}, {}
  for _, task in ipairs(plan.crafts) do
    local prev = tasks[task.recipe]
    if prev then
      prev.count = prev.count + task.count
    else
      tasks[task.recipe] = task
    end
  end
  local function visit(name)
    local task = tasks[name]
    if not task or done[name] or visiting[name] then
      return
    end
    visiting[name] = true
    for _, ingredient in pairs(force.recipes[name].ingredients) do
      visit(ingredient.name)
    end
    ordered[#ordered + 1] = task
    done[name] = true
  end
  for _, task in ipairs(plan.crafts) do
    visit(task.recipe)
  end
  plan.crafts = ordered
end

local function plan_for(p, c, order, direct_only, only, extra, portion, prices)
  local inv = c and c.get_main_inventory()
  local sites = prices and prices.sites or order.source and nearby(p, order, order.source) or {}
  -- Prefer stock already at the worksite. Count overlapping chests only once.
  local origin, seen = prices and prices.origin or {}, prices and prices.seen or {}
  for _, e in ipairs(sites) do
    seen[e.unit_number] = true
  end
  local packing = order.source == "factory" and order.departure and not order.arrived
  if packing and not prices then
    local home = {
      center = order.departure,
      radius = order.radius,
      exclude = order.exclude,
      station = order.station,
      protect = order.protect,
    }
    for _, e in ipairs(nearby(p, home, "factory")) do
      if not seen[e.unit_number] then
        origin[#origin + 1] = e
        seen[e.unit_number] = true
      end
    end
  end
  if not prices and not direct_only and c and (order.source or order.handcraft) then
    local q = Q.new(p, c, order, sites, origin, seen)
    local function build()
      return plan_for(p, c, order, direct_only, only, extra, portion, q)
    end
    -- A pickup-only job can compare sources and in-flight production,
    -- but it must never change into a crafting request.
    if not order.handcraft then
      return build()
    end
    return Q.compare(q, order, M.recipe, build)
  end
  local plan = {
    missing = {},
    pickup = {},
    pack = {},
    crafts = {},
    direct = {},
    remote = {},
    producing = {},
    live = {},
    eta = 0,
    compare = {},
    routes = {},
  }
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
    local producer
    if prices and not make and not prices.avoid[name] then
      producer = active_batch(p, order, name, prices, n)
    end
    if
      order.source
      and (M.simple(name) or (order.project or order.gift or order.action == "craft" or order.action == "fetch" or order.action == "collect") and M.carry(
        name
      ))
      and not make
    then
      if prices then
        n = Q.reserve(prices, plan, order, name, n, packing, visible, available, producer)
      else
        if not crates[name] then
          local count = 0
          for _, e in ipairs(sites) do
            count = count + available(e, order, name)
          end
          local extra = 0
          for _, e in ipairs(origin) do
            extra = extra + available(e, order, name)
          end
          crates[name] = { site = count, home = extra }
        end
        local sources = crates[name]
        if n > sources.site + sources.home and not sources.checked then
          sources.checked = true
          local nfar, _, scanning, example = farther(p, order, name, seen, c and c.position or p.position)
          if nfar > 0 then
            if packing then
              sources.home = sources.home + nfar
            else
              sources.site = sources.site + nfar
            end
            plan.remote[name] = example
          end
          if scanning and n > sources.site + sources.home then
            plan.searching = true
          end
        end
        local here = math.min(n, sources.site)
        sources.site = sources.site - here
        local pack = math.min(n - here, sources.home)
        sources.home = sources.home - pack
        if pack > 0 then
          plan.pack[name] = (plan.pack[name] or 0) + pack
        end
        take = here + pack
        if take > 0 then
          plan.pickup[name] = (plan.pickup[name] or 0) + take
          n = n - take
        end
      end
    end
    if n <= 0 then
      return
    end
    if not make and not (prices and prices.avoid[name]) then
      if not prices then
        producer = active_batch(p, order, name)
      end
      if producer then
        if prices then
          Q.active(prices, plan, producer, name, n)
        end
        plan.live[name] = producer
        plan.producing[name] = (plan.producing[name] or 0) + n
        return
      end
    end
    local station = not direct_only and configured(p, order, name, prices, n) or nil
    local duration
    if prices then
      station, duration = Q.method(prices, order, name, n, M.recipe, station)
    end
    local machine = station and station.name or order.fabricate and "assembling-machine-1" or "character"
    local r, yield = M.recipe(p.force, name, machine)
    local assembly_only = false
    if not r and not station and order.portable_machine and machine == "character" then
      r, yield = M.recipe(p.force, name, order.portable_machine)
      assembly_only = r ~= nil
    end
    if not direct_only and r and (order.fabricate or order.handcraft) and not path[name] then
      local count = math.ceil(n / yield)
      plan.eta = plan.eta + (duration or count * r.energy)
      path[name] = true
      for _, ing in ipairs(r.ingredients) do
        need(ing.name, ing.amount * count)
      end
      path[name] = nil
      plan.crafts[#plan.crafts + 1] =
        { recipe = name, count = count, station = station, fixed = station ~= nil, assembly_only = assembly_only }
      stock[name] = stock[name] + count * yield - n
    else
      if make and p.force.recipes[name] and not p.force.recipes[name].enabled then
        plan.locked = plan.locked or name
      end
      plan.missing[name] = (plan.missing[name] or 0) + n
    end
  end
  -- Never try to bootstrap an assembler from itself.
  if not direct_only and order.station_site and not order.station then
    path["assembling-machine-1"] = true
    need("assembling-machine-1", 1, false)
    path["assembling-machine-1"] = nil
  end
  if order.tools then
    for _, name in ipairs(util.sorted_keys(order.tools)) do
      need(name, order.tools[name], false)
    end
  end
  -- Keep finished requested products separate from consumable ingredients.
  -- This also protects other targets while a blocked group makes partial progress.
  local goals = util.sorted_keys(order.need)
  if order.requests or portion then
    for _, name in ipairs(goals) do
      stock[name] = math.max(0, amount(inv, name) - order.need[name])
    end
  end
  for _, name in ipairs(goals) do
    local gap = order.need[name] - amount(inv, name)
    if gap > 0 then
      plan.direct[name] = gap
    end
    if not only or only == name then
      need(name, portion or order.requests and math.max(0, gap) or order.need[name], order.action == "craft")
    end
  end
  if extra then
    for _, name in ipairs(util.sorted_keys(extra)) do
      -- A future explicit order asks for additional units. Existing finished
      -- stock is not a new order. Only project common inputs and intermediates.
      stock[name] = 0
      need(name, extra[name], true)
    end
  end
  if order.requests or extra then
    batches(p.force, plan)
  end
  return plan
end

-- A permanent parts machine is an alternative, not a prerequisite. Evaluate
-- its own cost, raw materials and location separately from the line's bill.
local function line_plan(p, c, order)
  local base = {}
  for k, v in pairs(order) do
    base[k] = v
  end
  base.station_site, base.station, base.fabricate = nil, nil, nil
  local normal = plan_for(p, c, base, false)
  if not next(normal.missing) and #normal.crafts == 0 then
    return normal
  end
  local dedicated = plan_for(p, c, order, false)
  if #dedicated.crafts == 0 then
    return normal
  end
  local site = order.station_site
  dedicated.eta = dedicated.eta + (order.station and 0.5 or 2.75)
  if c then
    dedicated.eta = dedicated.eta + Q.trip(c, order.center, site)
  end
  if
    not next(normal.missing) and (next(dedicated.missing) or dedicated.searching or normal.eta <= dedicated.eta)
  then
    return normal
  end
  if not order.station and dedicated.missing[site.n] then
    return normal
  end
  dedicated.workshop = true
  return dedicated
end

local function feasible_batch(p, c, order)
  if order.fabricate and order.handcraft and order.station_site then
    return line_plan(p, c, order)
  end
  if order.station_site and not order.station then
    local ready = plan_for(p, c, order, true)
    if not next(ready.missing) then
      return ready
    end
  end
  local plan = plan_for(p, c, order, false)
  if order.action ~= "craft" or not next(plan.missing) or plan.searching then
    return plan
  end
  local names = util.sorted_keys(plan.direct)
  if order.requests then
    for _, name in ipairs(names) do
      local one = plan_for(p, c, order, false, name)
      if not next(one.missing) and not one.searching and #one.crafts > 0 then
        return one
      end
    end
  end
  -- Keep the original absolute target, including pre-order stock. Try just one
  -- unit before looking for the largest feasible batch, so a blocked order
  -- costs one extra probe per product. Each probe uses the same recipe ledger.
  for _, name in ipairs(names) do
    local upper = math.min(500, plan.direct[name] - 1)
    if upper > 0 and p.force.recipes[name] and p.force.recipes[name].enabled then
      local function probe(n)
        local part = plan_for(p, c, order, false, name, nil, n)
        if not part.searching and not next(part.missing) and #part.crafts > 0 then
          part.portion = { item = name, count = n, remaining = plan.direct[name] - n }
          return part
        end
      end
      local best = probe(1)
      if best then
        local low = 1
        while low < upper do
          local mid = math.ceil((low + upper) / 2)
          local part = probe(mid)
          if part then
            best, low = part, mid
          else
            upper = mid - 1
          end
        end
        return best
      end
    end
  end
  return plan
end

function M.plan(p, c, order)
  local plan = feasible_batch(p, c, order)
  -- A known shortage may prevent even a partial batch or the next placement.
  -- Defer long supply trips until they can unblock the work. Explicit pickup
  -- requests and feasible partial batches still have unbounded range.
  if
    next(plan.missing) and (order.action == "craft" or order.build or order.project or order.refit or order.works)
  then
    for name in pairs(plan.remote) do
      plan.pickup[name], plan.pack[name], plan.routes[name] = nil, nil, nil
    end
    for name, machine in pairs(plan.live) do
      if util.dist(machine.position, order.center) > (order.radius or 48) then
        plan.live[name], plan.producing[name] = nil, nil
      end
    end
  end
  return plan
end

-- A building order retains its own bill, approval and site. While gathering,
-- extend only purchases and intermediate batches it already needs. Future
-- products are still made when their craft order actually runs.
function M.share(p, c, o, plan, queue)
  if
    not (
      o.handcraft
      and (o.build or o.project or o.works or o.action == "bring")
      and not o.fabricate
      and not o.review
      and queue
      and #queue > 0
    )
    or next(plan.missing)
    or plan.searching
  then
    return
  end
  local extra = {}
  for _, entry in ipairs(queue) do
    local job = entry.order
    if job.action == "craft" and job.surface == o.surface and not entry.resume then
      for _, r in ipairs(job.requests or { job }) do
        extra[r.item] = (extra[r.item] or 0) + r.count
      end
      break
    end
  end
  if not next(extra) then
    return
  end
  local ok, joint = pcall(plan_for, p, c, o, false, nil, extra)
  if not ok or joint.searching or next(joint.missing) then
    return
  end
  for name, n in pairs(plan.pickup) do
    if not extra[name] then
      plan.pickup[name] = math.max(n, joint.pickup[name] or 0)
    end
  end
  local task, combined = plan.crafts[1], joint.crafts[1]
  if
    task
    and combined
    and not extra[task.recipe]
    and not o.need[task.recipe]
    and combined.recipe == task.recipe
    and combined.station == task.station
    and combined.count > task.count
  then
    -- Do not pull a dependency ahead of the inputs needed for the larger batch.
    local inv = c.get_main_inventory()
    for _, i in pairs(p.force.recipes[task.recipe].ingredients) do
      if amount(inv, i.name) < i.amount * combined.count then
        return
      end
    end
    task.count = combined.count
  end
end

-- Transfer real stacks, including residual ammunition, health and equipment.
-- transfer_stack can move only part of a stack even when it returns false.
function M.transfer(from, into, item, count, quality)
  quality = quality or "normal"
  local moved = 0
  for i = 1, #from do
    local src = from[i]
    if src.valid_for_read and src.name == item and src.quality.name == quality then
      for pass = 1, 2 do
        for j = 1, #into do
          local dest = into[j]
          if
            (pass == 1 and dest.valid_for_read and dest.name == item and dest.quality.name == quality)
            or (pass == 2 and not dest.valid_for_read)
          then
            local before = src.count
            dest.transfer_stack(src, math.min(before, count - moved))
            local same = src.valid_for_read and src.name == item and src.quality.name == quality
            moved = moved + before - (same and src.count or 0)
            if moved >= count or (not same and src.valid_for_read) then
              return moved
            end
            if not same then
              break
            end
          end
        end
        if not src.valid_for_read then
          break
        end
      end
    end
  end
  return moved
end

-- Keep non-normal quality stock out of ordinary bills and handcrafts.
local function special_inventory(p, e, zones)
  if
    e.valid
    and e.surface == p.surface
    and Factory.ours(e, p.force)
    and Factory.allowed(e)
    and not Factory.protected(e, zones)
    and e.type ~= "transport-belt"
  then
    return inventory(e, "factory")
  end
end
function M.quality_source(p, c, row, zones)
  local best, d
  for _, e in ipairs(Factory.sources(p, "factory", row.item .. "/" .. row.quality)) do
    local inv = special_inventory(p, e, zones)
    if inv and inv.get_item_count({ name = row.item, quality = row.quality }) > 0 then
      local dist = util.dist(c.position, e.position)
      if not best or dist < d then
        best, d = e, dist
      end
    end
  end
  return best
end
function M.quality_pickup(p, c, row, e, zones)
  local inv = special_inventory(p, e, zones)
  local dest = c.get_main_inventory()
  local n = row.count - dest.get_item_count({ name = row.item, quality = row.quality })
  if n > 0 and inv and util.dist(c.position, e.position) <= 4 then
    local taken = M.transfer(inv, dest, row.item, n, row.quality)
    if taken > 0 then
      Factory.changed(e)
    else
      row.retry = game.tick + 300
    end
  end
end

local function move(from, into, item, n, belt)
  if not from or not into or not M.carry(item) then
    return 0
  end
  local count = math.min(n, amount(from, item), into.get_insertable_count(spec(item)))
  if count <= 0 then
    return 0
  end
  local stack = { name = item, quality = "normal", count = count }
  if not belt and prototypes.item[item].type ~= "item" then
    return M.transfer(from, into, item, count)
  end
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

function M.stock(p, items)
  local grouped = { chests = {}, belts = {}, outputs = {} }
  for _, e in ipairs(nearby(p, { center = p.position, radius = 48 }, "factory")) do
    local bucket = e.type == "transport-belt" and grouped.belts
      or (e.type == "assembling-machine" or e.type == "furnace") and grouped.outputs
      or grouped.chests
    for _, item in ipairs(items) do
      if M.simple(item) then
        bucket[item] = (bucket[item] or 0) + total(e, "factory", item)
      end
    end
  end
  return grouped
end

function M.supplies(p, c, items)
  local result = { engineer = {}, chests = {} }
  local sites = nearby(p, { center = p.position, radius = 48 }, "fetch")
  local seen = {}
  for _, e in ipairs(sites) do
    seen[e.unit_number] = true
  end
  for _, item in ipairs(items) do
    if M.carry(item) then
      local count = 0
      for _, e in ipairs(sites) do
        count = count + total(e, "fetch", item)
      end
      result.chests[item] = count + farther(p, { source = "fetch" }, item, seen, p.position)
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
  if
    t.await_batch
    and (not t.site or not t.site.valid or t.site.force ~= c.force or t.site.surface ~= c.surface)
  then
    return "done"
  end
  if inv.get_insertable_count(spec(t.item)) == 0 then
    return "failed", "backpack full"
  end
  local e = t.site
  if
    t.planned
    and (
      not e
      or not e.valid
      or c.surface ~= e.surface
      or not Factory.ours(e, c.force)
      or not visible(e, t, Scanner.read_map_tags({ surface = c.surface.name }).no_ai)
      or available(e, t, t.item) == 0
    )
  then
    return "done"
  end
  if not e or not e.valid or c.surface ~= e.surface or not Factory.ours(e, c.force) then
    t.site, t.walking = nil, nil
    for _, v in ipairs(nearby(c, t, t.source)) do
      if not t.skip[v.unit_number] and available(v, t, t.item) > 0 then
        e, t.site = v, v
        break
      end
    end
    if not t.site then
      local _, remote = farther(c, t, t.item, t.skip, c.position)
      e, t.site = remote, remote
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
      if t.unreachable and e.unit_number then
        t.unreachable[e.unit_number] = game.tick + 3600
      end
      if t.await_batch then
        return "failed", "production site unreachable"
      end
      if t.planned then
        return "done"
      end
      t.skip[e.unit_number or e], t.site = true, nil
    end
    return "running"
  end
  t.walking = nil
  if not visible(e, t, Scanner.read_map_tags({ surface = c.surface.name }).no_ai) then
    t.site = nil
    return "running"
  end
  if t.await_batch then
    local r, q = e.get_recipe()
    if not r or r.name ~= t.item or (q and q.name ~= "normal") then
      return "done"
    end
    if available(e, t, t.item) == 0 then
      -- Only stalled production has a budget. A walk can take as long as needed.
      t.arrived = t.arrived or game.tick
      if game.tick - t.arrived > 3600 then
        if t.batch_until then
          t.batch_until[t.item] = game.tick - 1
        end
        return "done"
      end
      return e.is_crafting() and "running" or "done"
    end
    move(e.get_output_inventory(), inv, t.item, math.min(left, available(e, t, t.item)))
    return "done"
  end
  if t.source == "belt" or e.type == "transport-belt" then
    local take = math.min(left, available(e, t, t.item))
    for i = 1, 2 do
      local n = move(e.get_transport_line(i), inv, t.item, take, true)
      left, take = left - n, take - n
    end
  else
    left = left - move(inventory(e, t.source), inv, t.item, math.min(left, available(e, t, t.item)))
  end
  t.site = nil
  return (t.planned or left <= 0) and "done" or "running"
end

-- Manufacture construction parts in a dedicated assembler. Work within reach,
-- transfer actual ingredients, and wait for the machine's own production.
function M.fabricate(a, t, go)
  local c, e = a.entity, t.station
  if not e or not e.valid or c.surface ~= e.surface or c.force ~= e.force then
    return "failed", "workshop lost"
  end
  if util.dist(c.position, e.position) > c.reach_distance - 0.5 then
    if go(a, t, e.position, math.max(1, c.reach_distance - 1)) == "failed" then
      return "failed", "workshop unreachable"
    end
    return "running"
  end
  local inv = c.get_main_inventory()
  t.production_start = t.production_start or game.tick
  if game.tick - t.production_start > 10800 then
    return "failed", "assembly timed out, check workshop power"
  end
  local input = e.get_inventory(defines.inventory.crafter_input)
  local output = e.get_output_inventory()
  if not t.loaded then
    if t.fixed then
      local r, q = e.get_recipe()
      if
        not r
        or r.name ~= t.recipe
        or (q and q.name ~= "normal")
        or not e.active
        or e.energy <= 0
        or not Factory.allowed(e)
        or Factory.protected(e, Scanner.read_map_tags({ surface = c.surface.name }).no_ai)
      then
        return "done"
      end
    end
    if not input.is_empty() or not output.is_empty() or e.is_crafting() or (not t.fixed and e.get_recipe()) then
      if t.fixed then
        return "done"
      end
      return "failed", "workshop changed"
    end
    local r, yield = M.recipe(c.force, t.recipe, e.name)
    if not r then
      return "failed", "workshop recipe locked"
    end
    local n = math.min(10, t.count)
    for _, i in pairs(r.ingredients) do
      n = math.min(
        n,
        math.floor(amount(inv, i.name) / i.amount),
        math.floor(prototypes.item[i.name].stack_size / i.amount)
      )
    end
    if n < 1 then
      return "failed", "workshop ingredients missing"
    end
    if not t.fixed then
      e.set_recipe(t.recipe)
    end
    if not e.get_recipe() or e.get_recipe().name ~= t.recipe then
      return "failed", "workshop recipe rejected"
    end
    input = e.get_inventory(defines.inventory.crafter_input)
    for _, i in pairs(r.ingredients) do
      local count = i.amount * n
      if move(inv, input, i.name, count) ~= count then
        return "failed", "workshop could not accept inputs"
      end
    end
    t.loaded = n * yield
    t.batch = t.loaded
    if t.fixed then
      t.dispatched = true
      return "done"
    end
    return "running"
  end
  if not e.get_recipe() or e.get_recipe().name ~= t.recipe then
    return "failed", "workshop recipe changed"
  end
  t.loaded = t.loaded - move(output, inv, t.recipe, t.loaded)
  if t.fixed and (t.loaded <= 0 or (not e.is_crafting() and input.is_empty() and output.is_empty())) then
    return "done"
  end
  if t.loaded <= 0 and not e.is_crafting() and input.is_empty() and output.is_empty() then
    if not t.fixed then
      e.set_recipe(nil)
    end
    return "done"
  end
  return "running"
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
