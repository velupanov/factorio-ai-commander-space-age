-- The game decides whether a job changes an existing building or requires removal.
local A = require("modules.agent_controller")
local B = require("modules.builder")
local S = require("modules.materials")
local Lines = require("modules.production_line")
local Redesign = require("modules.redesign_plan")
local Change = require("modules.redesign_work")
local Blueprints = require("modules.blueprints")
local Recovery = require("modules.recovery")
local Civil = require("modules.civil_works")
local Recipes = require("modules.machine_recipes")
local Circuit = require("modules.circuit_work")
local Robots = require("modules.robot_work")
local Portable = require("modules.portable")
local Beacons = require("modules.beacons")
local Queue = require("modules.work_queue")
local Routes = require("modules.walk_routes")
local RouteMap = require("modules.route_map")
local Progress = require("modules.work_progress")
local Opportunities = require("modules.opportunities")
local util = require("modules.util")
local M = {}
local blocks = {
  solar = { "solar-panel", "accumulator", "substation" },
  steam = {
    "boiler",
    "steam-engine",
    "offshore-pump",
    "pipe",
    "transport-belt",
    "inserter",
    "small-electric-pole",
  },
  smelting = { "stone-furnace", "transport-belt", "inserter", "small-electric-pole" },
}
local function integer(n, lo, hi)
  return type(n) == "number" and n >= lo and n <= hi and n == math.floor(n)
end
local function live()
  return A.entity_of("main")
end
local function state()
  return storage.companion_work
end
local Goals = require("modules.goals")
local function msg(items)
  return next(items) and S.list(items) or "none"
end
local function error_result(code)
  return nil, { error = code }
end

-- One or more separately supplied rows. Inserters face their pickup tile.
local function line(a, x, y)
  local list = {}
  for i = 0, a.count - 1 do
    local function put(name, dx, dy, dir, recipe)
      list[#list + 1] = { n = name, x = x + dx + 0.5, y = y + i * 4 + dy + 0.5, d = dir or 0, r = recipe }
    end
    put("iron-chest", 0, 1)
    put("inserter", 1, 1, 12)
    put("assembling-machine-1", 3, 1, 0, a.item)
    put("inserter", 5, 1, 12)
    put("iron-chest", 6, 1)
    put("small-electric-pole", 1, 0)
    put("small-electric-pole", 5, 0)
  end
  return list
end

local function coverage(p, order)
  local network
  for _, e in ipairs(order.build.entities) do
    local found
    for _, v in pairs(p.surface.find_logistic_networks_by_construction_area({ e.x, e.y }, p.force)) do
      if v.all_construction_robots > 0 and (not network or v == network) then
        found = v
        break
      end
    end
    if not found then
      return nil
    end
    network = found
  end
  local missing = {}
  for name, n in pairs(order.need) do
    local left = n - network.get_item_count({ name = name, quality = "normal" })
    if left > 0 then
      missing[name] = left
    end
  end
  return missing
end

local function inspect(h, p, o, entities)
  local build = {
    mode = (o.bots or not live()) and "ghost" or "character",
    atomic = true,
    agent = "main",
    surface = o.surface,
    entities = entities,
  }
  for _, e in ipairs(entities) do
    local recipe = p.force.recipes[e.n]
    if not recipe or not recipe.enabled then
      return { error = "locked" }
    end
    if math.abs(e.x) >= 1000000 or math.abs(e.y) >= 1000000 then
      return { error = "range" }
    end
    if not p.force.is_chunk_charted(p.surface, { math.floor(e.x / 32), math.floor(e.y / 32) }) then
      return { error = "uncharted" }
    end
  end
  local res = h.check_placement(build)
  if
    res.preflight.conflict > 0
    or not next(res.need)
    or ((o.action == "line" or o.action == "optimize") and res.preflight.exists > 0)
  then
    return { error = "conflict", preflight = res.preflight }
  end
  if res.preflight.clearable > 0 then
    local found = {}
    for i, raw in ipairs(entities) do
      local st, info = B.classify(
        p.surface,
        p.force,
        B.normalize(raw, i),
        build.mode,
        storage.config.human_margin,
        nil,
        A.entity_unit_set()
      )
      if st == "clearable" then
        for _, e in ipairs(info) do
          local duplicate = false
          for _, slot in ipairs(found) do
            if slot.entity == e then
              duplicate = true
              break
            end
          end
          if not duplicate then
            found[#found + 1] = { entity = e, x = e.position.x, y = e.position.y, name = e.name }
          end
        end
      end
    end
    if #found == 0 then
      return { error = "conflict" }
    end
    o.clearance = found
  else
    o.clearance = nil
  end
  build.mode, build.dry_run = o.bots and "ghost" or "character", nil
  o.build, o.need = build, res.need
  if o.bots then
    o.missing = coverage(p, o)
    if not o.missing then
      return { error = "robots" }
    end
  end
  return { preflight = res.preflight }
end

local function optimize(h, p, o, a)
  if a.item and not S.simple(a.item) then
    return { error = "item" }
  end
  local choices, n, boiler = Opportunities.scan(p, a.item, o.site)
  local function check(list)
    return inspect(h, p, o, list)
  end
  local function report(result)
    if result.error then
      return result
    end
    result.machines = n
    result.targets = #choices
    result.product = o.item
    result.repair = o.line and o.line.target ~= nil
    o.description = ("Inspected %d machines. "):format(n) .. o.description
    if o.line then
      o.description = o.description .. " Verify a fresh batch after construction."
    end
    return result
  end
  if boiler and (not a.item or o.site) and not o.bots then
    local pos = boiler.position
    o.destination, o.item, o.count = boiler, "coal", 10
    o.need = { coal = 10 }
    o.description = ("Restore fuel to the dry boiler at (%g, %g) with 10 coal."):format(pos.x, pos.y)
    return report({})
  end
  local failure
  for i = 1, math.min(#choices, 4) do
    local result = Lines.upgrade(p, o, choices[i], check)
    if not result.error then
      return report(result)
    end
    failure = failure or result
  end
  if failure then
    return failure
  end
  if o.site then
    return { error = "site_changed" }
  end
  if a.item then
    o.item, o.count = a.item, 1
    return report(Lines.prepare(p, o, { item = a.item, count = 1 }, check))
  end
  if n == 0 then
    -- At a mining outpost the next step can be a first smelter. Require
    -- actual ore, fuel and power before offering it.
    for _, item in ipairs({ "iron-plate", "copper-plate" }) do
      o.item, o.count = item, 1
      local result = Lines.prepare(p, o, { item = item, count = 1 }, check)
      if not result.error then
        o.description = "Local ore and coal are available for a first smelter. " .. o.description
        return report(result)
      end
      if result.error == "grid" then
        return result
      end
    end
  end
  return { error = "healthy", machines = n }
end

local function manufacturing_plan(h, p, c, o, res)
  local assembler = p.force.recipes["assembling-machine-1"]
  if not assembler or not assembler.enabled or storage.config.auto_craft == false then
    return
  end
  local site, station = Lines.workshop(p, o)
  if not site then
    return
  end
  if station then
    if not B.is_ai_built(station) then
      return
    end
  else
    local workshop = { surface = o.surface, action = "line" }
    if inspect(h, p, workshop, { site }).error then
      return
    end
    o.station_clearance = workshop.clearance
  end
  o.station_site, o.station, o.fabricate = site, station, true
  local trial = S.plan(p, c, o)
  if #trial.crafts == 0 or (o.handcraft and not trial.workshop) then
    o.station_site, o.station, o.fabricate, o.station_clearance = nil, nil, nil, nil
    return
  end
  local products = {}
  for _, task in ipairs(trial.crafts) do
    products[task.recipe] = (products[task.recipe] or 0) + task.count
  end
  res.manufacture = products
  local what = station and "reuse the parts assembler" or "build one additional assembling-machine-1"
  o.description = o.description
    .. (" If needed, %s at (%g, %g) for these recipe batches: %s."):format(what, site.x, site.y, msg(products))
  return trial
end

local function held(c, item)
  return S.amount(c and c.get_main_inventory(), item)
end
local function worksite(p, center)
  return { surface = p.surface, force = p.force, position = center }
end

local function prepare_here(h, player, a, site, refit)
  local act, c = a.action, live()
  local p = site and worksite(player, site.position) or player
  if act == "set_recipe" then
    return Recipes.prepare(player, a)
  end
  if act == "circuit" then
    return Circuit.prepare(player, { action = act, surface = player.surface.name }, a)
  end
  if act == "stop" then
    return { action = act, surface = p.surface.name, description = "Stop work and stay here." }, {}
  end
  if c and (c.surface ~= p.surface or c.force ~= p.force) then
    return error_result("surface")
  end
  local o = {
    action = act,
    surface = p.surface.name,
    center = { x = p.position.x, y = p.position.y },
    radius = 48,
    handcraft = storage.config.auto_craft ~= false,
    source = storage.config.auto_supply ~= false and "factory" or nil,
    bots = a.mode == "bots",
    site = site,
  }
  local anchor
  if (act == "line" or act == "row") and integer(a.x, -999999, 999999) and integer(a.y, -999999, 999999) then
    anchor = { x = a.x, y = a.y }
  elseif
    (act == "iron-plate" or act == "copper-plate" or act == "solar" or act == "steam")
    and a.entities
    and a.entities[1]
  then
    anchor = { x = a.entities[1].x, y = a.entities[1].y }
  end
  if anchor and util.dist(anchor, p.position) > 48 then
    if not p.force.is_chunk_charted(p.surface, { math.floor(anchor.x / 32), math.floor(anchor.y / 32) }) then
      return error_result("uncharted")
    end
    o.center = anchor
    p = worksite(player, anchor)
  end
  if site or anchor then
    local start = c and c.position or player.position
    local distance = util.dist(start, o.center)
    if distance > 48 or util.dist(player.position, o.center) > 48 then
      o.departure = { x = start.x, y = start.y }
      o.distance = math.ceil(distance)
    end
  end
  if
    o.bots
    and act ~= "line"
    and act ~= "row"
    and act ~= "optimize"
    and act ~= "solar"
    and act ~= "steam"
    and act ~= "iron-plate"
    and act ~= "copper-plate"
  then
    return error_result("item")
  end
  local res = {}
  if act == "fortify" or act == "freight" or act == "rail" or act == "schedule" then
    return Civil.prepare(p, c, o, a)
  end
  if act == "network" then
    return Robots.prepare(p, c, o, a)
  end
  if act == "beacon" then
    return Beacons.prepare(p, c, o, a)
  end
  if act == "kit" then
    return Portable.kit(p, c, o)
  end
  if act == "recover" then
    return Recovery.prepare(p, c, o, a)
  end
  if act == "spawn" or act == "follow" then
    o.description = c and "Follow you between jobs." or "Join you empty-handed and follow you between jobs."
    return o, res
  end
  if refit then
    o.refit, o.need, o.description = refit, refit.need, refit.description
    o.item, o.count = refit.old[1].item, #refit.old
    o.source = storage.config.auto_supply ~= false and "factory" or nil
    o.protect = {}
    for _, s in ipairs(refit.old) do
      o.protect[s.entity.unit_number] = true
      for _, port in ipairs(s.ports) do
        o.protect[port.endpoint.unit_number] = true
      end
    end
    res.strategy, res.product = refit.strategy, refit.product
    res.sections = refit.sections and #refit.sections
    res.before_rate, res.after_rate = refit.before, refit.after
    res.reuse, res.spare, res.moves = refit.reused, refit.spare, {}
    for i, s in ipairs(refit.old) do
      res.moves[i] = { x = s.x, y = s.y, item = s.item, old = s.name, new = refit.replace[i] }
    end
    if refit.extra[1] then
      res.extra_x, res.extra_y = refit.extra[1].x, refit.extra[1].y
    end
  elseif act == "optimize" then
    res = optimize(h, p, o, a)
  elseif
    act == "craft"
    or act == "fetch"
    or act == "belt"
    or act == "collect"
    or act == "line"
    or act == "row"
    or act == "supply"
    or act == "hand"
    or act == "bring"
    or act == "refuel"
  then
    local carrying = act == "craft" or act == "hand" or act == "bring" or act == "fetch" or act == "collect"
    if
      not (S.simple(a.item) or carrying and S.carry(a.item))
      or not integer(a.count, 1, (act == "line" or act == "row") and 6 or 500)
    then
      return error_result("item")
    end
    o.item, o.count = a.item, a.count
    if act == "hand" or act == "bring" then
      o.gift = true
      if act == "bring" then
        o.source = "factory"
        if not S.simple(o.item) and not S.recipe(p.force, o.item, "character") then
          o.handcraft = false
        end
      end
      o.need = act == "hand" and {} or { [o.item] = o.count }
      if act == "hand" then
        o.handcraft, o.source = false, nil
      end
      o.description = (act == "hand" and "Hand you up to " or "Gather and bring you ")
        .. o.count
        .. " "
        .. o.item
        .. "."
    elseif act == "refuel" or act == "supply" then
      if act == "refuel" and a.item ~= "coal" then
        return error_result("item")
      end
      o.destination = S.consumer(p, o)
      if not o.destination then
        return error_result("target")
      end
      o.handcraft = act == "supply" and storage.config.auto_craft ~= false
      o.need = { [a.item] = a.count }
      local pos = o.destination.position
      o.description = ("Deliver up to %d %s to %s at (%g, %g)."):format(
        a.count,
        a.item,
        o.destination.name,
        pos.x,
        pos.y
      )
    elseif act == "line" then
      if a.x ~= nil or a.y ~= nil then
        if not integer(a.x, -1000000, 1000000) or not integer(a.y, -1000000, 1000000) then
          return error_result("line_range")
        end
      end
      res = Lines.prepare(p, o, a, function(list)
        return inspect(h, p, o, list)
      end)
    elseif act == "row" then
      if not S.recipe(p.force, a.item, "assembling-machine-1") then
        return error_result("line")
      end
      if a.x ~= nil or a.y ~= nil then
        if not integer(a.x, -1000000, 1000000) or not integer(a.y, -1000000, 1000000) then
          return error_result("range")
        end
        res = inspect(h, p, o, line(a, a.x, a.y))
      else
        local x, y = math.floor(p.position.x), math.floor(p.position.y)
        for _, d in ipairs({
          { 5, 2 },
          { -12, 2 },
          { 5, -10 },
          { -12, -10 },
          { 16, 2 },
          { -24, 2 },
          { 2, 14 },
          {
            2,
            -20,
          },
        }) do
          res = inspect(h, p, o, line(a, x + d[1], y + d[2]))
          if res.error ~= "conflict" then
            break
          end
        end
      end
      o.description = "Build "
        .. a.count
        .. " chest-fed assembler row(s) for "
        .. a.item
        .. ". Feed the west chest and connect power."
    else
      if act == "craft" then
        if
          not S.recipe(p.force, a.item, "character", true)
          and not S.configured(p, o, a.item)
          and not (storage.config.auto_craft ~= false and S.recipe(p.force, a.item, "assembling-machine-1"))
        then
          return error_result("recipe")
        end
        o.handcraft = true
      else
        o.handcraft, o.source = false, act
      end
      o.need = { [a.item] = held(c, a.item) + a.count }
      local label = ({
        craft = "Make at least",
        fetch = "Fetch from chests:",
        belt = "Take from belts:",
        collect = "Take from machine or line outputs:",
      })[act]
      o.description = label .. " " .. a.count .. " " .. a.item .. "."
    end
  else
    local allowed = (act == "iron-plate" or act == "copper-plate") and blocks.smelting
      or (act == "steam" or act == "solar") and blocks[act]
    assert(allowed and o.surface == "nauvis" and type(a.entities) == "table" and #a.entities >= 1)
    local list = {}
    for _, e in ipairs(a.entities) do
      local valid = false
      for _, name in ipairs(allowed) do
        if e.n == name then
          valid = true
          break
        end
      end
      assert(valid and (not e.d or e.d == 0 or e.d == 4 or e.d == 8 or e.d == 12))
      list[#list + 1] = { n = e.n, x = e.x, y = e.y, d = e.d or 0 }
    end
    res = inspect(h, p, o, list)
    o.description = "Build " .. act .. ". You will need to connect external feeds and power."
  end
  if res.error then
    return nil, res
  end
  if act == "optimize" or o.line then
    o.handcraft = o.line ~= nil and storage.config.auto_craft ~= false
    o.exclude = o.line and o.line.target
    o.source = storage.config.auto_supply ~= false and "factory" or nil
    if act == "optimize" and o.build and not o.bots and a.mode ~= "hand" then
      local gap = coverage(p, o)
      if gap and not next(gap) then
        o.bots, o.missing, o.build.mode = true, gap, "ghost"
      end
    end
    res.robots = o.bots
  end
  if o.build then
    local e = o.build.entities[1]
    o.description = o.description
      .. (" First placement (%g, %g). %s Needs %s."):format(
        e.x,
        e.y,
        o.bots and "Blueprint with construction robots." or "Walking build.",
        msg(o.need)
      )
    res.x, res.y = e.x, e.y
  end
  if not o.bots then
    local plan = S.plan(p, c, o)
    if o.source == "factory" then
      o.description = o.description .. " Use chests, machine outputs and belts on this surface for parts."
    end
    if o.line and (next(plan.missing) or #plan.crafts > 0) then
      plan = manufacturing_plan(h, p, c, o, res) or plan
    end
    o.missing = plan.searching and {} or plan.missing
    res.locked, res.portion = plan.locked, plan.portion
    if plan.locked then
      o.description = o.description .. " Waiting for research to unlock " .. plan.locked .. "."
    elseif plan.portion then
      o.description = o.description
        .. (" Starting with %d, keeping %d queued."):format(plan.portion.count, plan.portion.remaining)
    end
    res.searching_stock = plan.searching or false
    res.remote = plan.remote
    res.in_production = plan.producing
    if next(plan.producing) then
      o.description = o.description
        .. " Collect fresh output from working machines for "
        .. msg(plan.producing)
        .. "."
    end
    if plan.searching then
      o.description = o.description .. " Checking factory stock."
    end
    res.pickup = plan.pickup
    if next(plan.pack) then
      res.pack = plan.pack
      o.description = o.description .. " Pack at departure: " .. msg(plan.pack) .. "."
    end
    if o.source == "fetch" then
      o.description = o.description .. " I can use supply chests across this surface."
    end
    if next(plan.pickup) then
      o.description = o.description .. " Collect " .. msg(plan.pickup) .. "."
    end
    if #plan.crafts > 0 and not o.fabricate then
      for _, task in ipairs(plan.crafts) do
        if task.fixed then
          res.manufacture = res.manufacture or {}
          res.manufacture[task.recipe] = (res.manufacture[task.recipe] or 0) + task.count
        end
      end
      o.description = o.description .. " Compare travel, assembly and handcraft time as stock changes."
    end
  end
  if next(o.missing) and not res.locked then
    o.description = o.description
      .. (o.bots and " Missing from robot network: " or " Still needed: ")
      .. msg(o.missing)
      .. "."
  end
  if site or o.departure then
    res.site_x, res.site_y, res.surface = o.center.x, o.center.y, p.surface.index
    if o.departure then
      res.distance = o.distance
      o.description = ("Walk %d tiles from (%g, %g) to (%g, %g) on this surface. "):format(
        o.distance,
        math.floor(o.departure.x),
        math.floor(o.departure.y),
        o.center.x,
        o.center.y
      ) .. o.description
    end
  end
  -- Approval is derived entirely from the prepared local operations. The
  -- client cannot select, waive, or add review by supplying a flag.
  local reasons = {}
  if refit then
    reasons[#reasons + 1] = "dismantle"
  end
  if o.line and o.line.target then
    reasons[#reasons + 1] = "modify_line"
  end
  if o.station then
    reasons[#reasons + 1] = "change_recipe"
  end
  if o.clearance or o.station_clearance then
    reasons[#reasons + 1] = "clear"
    local names = {}
    for _, list in ipairs({ o.clearance or {}, o.station_clearance or {} }) do
      for _, v in ipairs(list) do
        names[#names + 1] = ("%s at (%g, %g)"):format(v.name, v.x, v.y)
      end
    end
    o.description = o.description .. " Remove " .. table.concat(names, ", ") .. "."
  end
  o.review = #reasons > 0
  res.review_reasons = reasons
  res.need = (o.build or refit) and o.need or { [o.item] = o.count }
  res.missing = o.missing
  return o, res
end

function M.sites(p, a)
  if a.surface and a.surface ~= p.surface.index then
    return { error = "surface" }
  end
  if a.item and not S.simple(a.item) then
    return { error = "item" }
  end
  local options = Opportunities.distant(p, a.item)
  local offset = a.offset or 0
  assert(integer(offset, 0, 2147483647))
  local out = { total = #options, rows = {}, surface = p.surface.index }
  for i = offset + 1, math.min(#options, offset + 24) do
    local entry = options[i]
    local e = entry.entity
    out.rows[#out.rows + 1] = {
      name = e.name,
      product = entry.item,
      x = e.position.x,
      y = e.position.y,
      distance = math.ceil(math.sqrt(entry.dist)),
      reason = entry.reason,
    }
  end
  if offset + 24 < #options then
    out.next_offset = offset + 24
  end
  return out
end

function M.prepare(h, p, a)
  if a.action == "redesign" then
    local plan, err = Redesign.choose(p, a)
    if not plan then
      return error_result(err)
    end
    return prepare_here(h, p, a, plan.anchor, plan)
  end
  if a.action ~= "optimize" then
    return prepare_here(h, p, a)
  end
  if a.surface and a.surface ~= p.surface.index then
    return error_result("surface")
  end
  if a.item and not S.simple(a.item) then
    return error_result("item")
  end
  if a.x ~= nil or a.y ~= nil then
    local e = Opportunities.at(p, a.x, a.y)
    if not e then
      return error_result("site_changed")
    end
    return prepare_here(h, p, a, e)
  end
  local fallback
  if not a.distant then
    local o, r = prepare_here(h, p, a)
    local local_failure =
      { healthy = true, grid = true, feeds = true, route = true, conflict = true, dense = true }
    if o or not local_failure[r.error] then
      return o, r
    end
    fallback = r
  end
  -- Each RPC gets a small batch. Let the game tick between batches on dense maps.
  local offset = a.site_offset or 0
  assert(integer(offset, 0, 28) and offset % 4 == 0)
  local options = Opportunities.distant(p, a.item)
  local first, report, why
  for i = offset + 1, math.min(offset + 4, #options) do
    local o, r = prepare_here(h, p, a, options[i].entity)
    if o then
      if not next(o.missing) then
        return o, r
      end
      if not first then
        first, report = o, r
      end
    else
      why = why or r
      if r.error == "busy" or r.error == "surface" then
        return nil, r
      end
    end
  end
  if not first and offset < 28 and #options > offset + 4 then
    return nil, { error = "searching", next_site = offset + 4 }
  end
  return first, report or why or fallback or { error = "no_distant" }
end

-- Pin the actual entity. A replacement at the same coordinates is a new job.
local function current(p, o)
  if o.recipe_change then
    return Recipes.current(p, o)
  end
  if o.circuit then
    return Circuit.current(p, o)
  end
  if o.robot then
    return Robots.current(p, o)
  end
  if o.beacons then
    return Beacons.current(p, o)
  end
  if o.works then
    return Civil.current(p, o)
  end
  if o.refit then
    return Redesign.valid(p, o.refit)
  end
  if not o.site then
    return not o.line or Lines.valid(p, o)
  end
  local e = o.site
  if
    not (
      e.valid
      and e.surface == p.surface
      and e.force == p.force
      and e.position.x == o.center.x
      and e.position.y == o.center.y
      and not e.to_be_deconstructed(p.force)
    )
  then
    return false
  end
  local choices, _, boiler = Opportunities.scan(worksite(p, o.center), o.item, e)
  if o.destination then
    return boiler == e
  end
  return choices[1] ~= nil and choices[1].entity == e and Lines.valid(p, o)
end

local function idle(a)
  return not a.ride and not a.task and #a.tasks == 0
end
local function follow(a, s)
  if s.follow and idle(a) then
    A.enqueue("main", {
      kind = "follow",
      player = s.owner,
      auto = true,
      mate_follow = true,
      journey = s.returning ~= nil,
      ticks = 18000,
    })
  end
end
local function interrupt_follow(a)
  local t = a.task or a.tasks[1]
  if t and t.kind == "follow" and #a.tasks <= (a.task and 0 or 1) then
    A.clear("main")
  end
end
local function cancel_craft(c)
  if c and c.crafting_queue_size > 0 then
    local q = c.crafting_queue
    if q and q[1] then
      c.cancel_crafting({ index = 1, count = q[1].count })
    end
  end
end

function M.stop(p)
  local s, a = state(), storage.agents.main
  if s and s.owner ~= p.index then
    return "This engineer belongs to another player."
  end
  if s and s.order and s.order.job then
    B.cancel(s.order.job)
  end
  if a then
    local running = a.task and a.task.rendezvous and a.tasks[1] or a.task
    if running and running.mate and running.kind == "craft" then
      cancel_craft(live())
    end
    B.cancel_for_agent("main")
    A.clear("main")
    a.mate_error = nil
  end
  RouteMap.clear()
  Recovery.pause(p, s and s.order)
  Goals.pause(p, "Stopped. Review the current step before resuming.")
  Blueprints.stop(p)
  storage.companion_work = nil
  return "Stopped. Existing buildings and any ghosts already placed remain."
end

function M.give(p, item, n)
  local s, c = state(), live()
  if not c or not s or s.owner ~= p.index then
    return "Ask me to join you first."
  end
  local sent = {}
  if item then
    if not integer(n, 1, 500) or not S.simple(item) then
      return "Use give ITEM COUNT with a regular material."
    end
    sent[item] = S.handover(p, c, item, n)
  else
    local o = s.order
    if not o or o.stage ~= "waiting" or o.bots then
      return "No personal handoff needed right now."
    end
    -- Prefer complete parts over their ingredients. Recompute before taking raw items.
    for _, field in ipairs({ "direct", "missing" }) do
      local plan = S.plan(p, c, o)
      if field == "missing" or o.build or o.project then
        for name, count in pairs(plan[field]) do
          local moved = S.handover(p, c, name, count)
          if moved > 0 then
            sent[name] = (sent[name] or 0) + moved
          end
        end
      end
    end
  end
  local list = S.list(sent)
  if list == "" then
    return "Come within reach with the requested normal-quality items and check backpack space."
  end
  if s.order then
    s.order.retry = 0
  end
  return "Received " .. list .. "."
end

-- A one-shot walk preempts the controller step, never Factorio's craft queue.
-- The suspended task keeps its started flag and receives production credit once.
function M.come(h, p)
  local s, c, a = state(), live(), storage.agents.main
  if not c or not s then
    return M.begin(h, p, { action = "follow", surface = p.surface.name })
  end
  if s.owner ~= p.index or c.surface ~= p.surface or c.force ~= p.force then
    return "I can't reach you on this surface."
  end
  local t = a.task or a.tasks[1]
  if not (t and t.rendezvous) then
    A.enqueue(
      "main",
      { kind = "follow", player = p.index, distance = 3, rendezvous = true, mate_follow = true, auto = true },
      true
    )
  end
  return c.crafting_queue_size > 0 and "Coming to you while I craft." or "Coming to you.", true
end

function M.begin(h, p, o, confirmed)
  if o.review and not confirmed then
    return "Review this order in the game first."
  end
  if o.action == "stop" then
    return M.stop(p), true
  end
  local s = state() or { owner = p.index, follow = true }
  if s.owner ~= p.index then
    return "This engineer belongs to another player."
  end
  if (s.order or (storage.agents.main and storage.agents.main.ride)) and o.need then
    storage.companion_work = s
    local joined, index = Queue.join(s, o, live())
    if joined then
      o.description = ("Added %d %s to the shared crafting plan."):format(o.count, o.item)
      return ("Rechecking common parts for %d craft requests."):format(joined),
        true,
        index > 0 and index or nil,
        joined
    end
    local index = Queue.append(s, o, confirmed)
    return ("Queued %s (%d waiting)."):format(o.action, index), true, index
  elseif s.order then
    s.follow = true
    return "I'll follow you between jobs.", true
  end
  if o.surface ~= p.surface.name or not current(p, o) then
    return "The selected machine, supplies or connections changed. Please ask for a new plan."
  end
  if not live() then
    h.spawn_ai_engineer({
      id = "main",
      surface = p.surface.name,
      position = p.position,
      name = "Engineer",
      no_starter_kit = true,
    })
  end
  local c, a = live(), storage.agents.main
  if not c or c.surface ~= p.surface or c.force ~= p.force then
    return "I cannot join you here."
  end
  interrupt_follow(a)
  if not idle(a) then
    return "Already busy. Stop the current job first."
  end
  a.companion, a.no_starter_kit, a.mate_error = true, true, nil
  c.destructible = false
  storage.companion_work = s
  s.returning = nil
  if not o.need then
    s.follow = true
    follow(a, s)
    return "I'll follow you.", true
  end
  o.parent, o.previous = nil, nil
  if o.project then
    o.project.started = true
  end
  if o.action == "craft" then
    Queue.start_craft(o, c)
  elseif o.action == "fetch" or o.action == "collect" or o.action == "belt" then
    o.need = { [o.item] = held(c, o.item) + o.count }
  end
  s.order = o
  o.stage = o.departure and "packing" or "preparing"
  o.started_at = game.tick
  if o.refit then
    Change.begin(o)
  end
  return "Starting " .. o.action .. ".", true
end

local function finish(a, s, text, say)
  Recovery.pause({ index = s.owner }, s.order)
  if s.order.project then
    s.order.project.started = nil
  end
  if s.order.blocked then
    B.cancel(s.order.blocked)
  end
  Goals.note(s.owner, s.order, text)
  local parent = s.order.parent
  if (s.order.departure or s.order.supply_trip) and s.follow and not parent then
    s.returning = { started_at = game.tick }
  end
  s.order = parent
  if parent then
    parent.retry = 0
    text = text .. " Resuming the previous order."
  else
    follow(a, s)
  end
  say(text)
end
local function pickup(o, item, n, c, packing, producer, route)
  o.batch_until = o.batch_until or {}
  if route or o.action == "craft" or o.action == "bring" then
    o.unreachable = o.unreachable or {}
  end
  A.enqueue("main", {
    site = route and route.entity or producer,
    planned = route ~= nil,
    await_batch = producer ~= nil,
    journey = true,
    kind = "mate_pickup",
    mate = true,
    item = item,
    initial = held(c, item),
    target = held(c, item) + (route and math.min(route.count, n) or n),
    source = o.source,
    reserve = o.reserve,
    station = o.station,
    exclude = o.exclude,
    protect = o.protect,
    center = packing and o.departure or o.center,
    skip_site = packing and o.center or nil,
    radius = o.radius,
    skip = {},
    unreachable = o.unreachable,
    batch_until = o.batch_until,
  })
end

local function searching(o, plan, say)
  if plan.searching then
    if o.stage ~= "searching" then
      say("Checking stock across this surface before asking for parts.")
    end
    o.stage, o.retry = "searching", game.tick + 60
    return true
  end
end

local function journey(p, s, a, c, say)
  local o = s.order
  if o.site and not o.site.valid then
    A.clear("main")
    return finish(a, s, "The approved machine is gone. I stopped the trip.", say)
  end
  if not idle(a) or c.crafting_queue_size > 0 then
    return
  end
  if o.stage == "traveling" then
    if util.dist(c.position, o.center) > 7 or not current(p, o) then
      return finish(a, s, "The site or its connections changed during travel. Please request a new plan.", say)
    end
    o.arrived, o.stage = true, "preparing"
    return say(("Arrived at (%g, %g). Checking the approved job."):format(o.center.x, o.center.y))
  end
  if not o.bots then
    if o.stage == "waiting" and game.tick < o.retry then
      return
    end
    local plan = S.plan(p, c, o)
    if searching(o, plan, say) then
      return
    end
    local item = util.sorted_keys(plan.pack)[1]
    if item then
      if not o.packing then
        say("Packing for the trip: " .. msg(plan.pack) .. ".")
      end
      o.stage, o.packing = "packing", true
      return pickup(o, item, plan.pack[item], c, true, nil, plan.routes[item])
    end
    if next(plan.missing) then
      local need = msg(plan.missing)
      if o.notice ~= need then
        say("Before leaving I need " .. need .. ". Stock a supply chest or use Give missing.")
      end
      o.stage, o.retry, o.notice, o.missing = "waiting", game.tick + 300, need, plan.missing
      return
    end
  end
  if not current(p, o) then
    return finish(a, s, "The selected machine or its connections changed before departure. Please ask again.", say)
  end
  o.stage, o.travel_start = "traveling", math.ceil(util.dist(c.position, o.center))
  A.enqueue("main", { kind = "goto", mate = true, journey = true, position = o.center, radius = 6 })
  say(("Walking to (%g, %g). You can stay here."):format(o.center.x, o.center.y))
end

local function gift(p, c, o, say)
  local owner = p.character
  if not owner or not owner.valid or owner.surface ~= c.surface or owner.force ~= c.force then
    o.stage = "carrying"
    return
  end
  local reach = math.min(5, c.reach_distance, owner.reach_distance)
  if util.dist(c.position, owner.position) > reach then
    o.stage = "carrying"
    A.enqueue(
      "main",
      { kind = "goto", mate = true, journey = true, position = owner.position, radius = math.max(0.5, reach - 1) }
    )
    return
  end
  local inv, dest = c.get_main_inventory(), owner.get_main_inventory()
  if not dest then
    return
  end
  if not o.delivered then
    o.delivered = 0
  end
  local left = o.count - o.delivered
  o.delivered = o.delivered + S.transfer(inv, dest, o.item, left)
  if o.delivered == o.count or held(c, o.item) == 0 then
    return ("Handed you %d of %d %s."):format(o.delivered, o.count, o.item)
  end
  if o.stage ~= "handoff" then
    say("Free some backpack space. I'll keep the remaining items for you.")
  end
  o.stage = "handoff"
end

local function advance(h, p, s, a, c, say)
  local o = s.order
  if not o then
    if s.returning then
      local dist = util.dist(c.position, p.position)
      s.returning.distance = s.returning.distance or dist
      if dist <= 6 then
        s.returning = nil
      end
    end
    return follow(a, s)
  end
  if o.bench then
    if a.mate_error then
      local why = a.mate_error
      a.mate_error = nil
      return finish(a, s, "Workshop trip stopped. " .. why, say)
    end
    if idle(a) and c.crafting_queue_size == 0 then
      local result = Portable.step(p, c, o, say)
      if result then
        return finish(a, s, result, say)
      end
    end
    return
  end
  if o.site then
    p = worksite(p, o.center)
  end
  if o.refit then
    Change.sample(o)
  end
  if
    o.refit
    and (o.sections or o.rebuilt or o.stage == "positioning" or o.stage == "changeover" or o.stage == "monitoring")
  then
    if a.mate_error then
      local reason = a.mate_error
      a.mate_error = nil
      return finish(a, s, "Redesign stopped. " .. reason .. ".", say)
    end
    if not idle(a) then
      return
    end
    local done = Change.advance(p, c, o, say)
    if done then
      return finish(a, s, done, say)
    end
    return
  end
  if o.cook and idle(a) then
    local task = o.cook
    local e = task.station
    if not a.mate_error and task.dispatched and e.valid then
      if e.is_crafting() and e.get_output_inventory().is_empty() and game.tick - task.production_start < 10800 then
        o.stage = "batch"
        return
      end
      task.dispatched, task.walking, task.production_start = nil, nil, nil
      o.stage = "collecting"
      A.enqueue("main", task)
      return
    end
    o.cook = nil
  end
  if o.project then
    if a.mate_error then
      if o.target then
        o.target.retry = game.tick + 600
      end
      say("Blueprint path blocked. I'll check other placements.")
      a.mate_error = nil
      o.stage = "preparing"
    end
    if not idle(a) or c.crafting_queue_size > 0 then
      return
    end
    if o.stage == "assisting" and game.tick < o.retry then
      return
    end
    if o.stage == "waiting" and game.tick < o.retry and o.target and (o.target.direct or o.target.ghost.valid) then
      return
    end
    local ok, result = Blueprints.choose(p, c, o, say)
    if result then
      return finish(a, s, result, say)
    end
    if not ok then
      return
    end
    if o.stage == "waiting" then
      o.retry = 0
    end
  end
  if o.stage == "testing" then
    local report = Lines.verify(p, o, say)
    if report then
      return finish(a, s, report, say)
    end
    return
  end
  if o.stage == "workshop" then
    local job = B.get_job(o.job)
    if job and job.state == "running" then
      return
    end
    local site = o.station_site
    local e = p.surface.find_entity(site.n, { site.x, site.y })
    if
      not job
      or job.state ~= "done"
      or job.placed ~= 1
      or not e
      or e.force ~= p.force
      or not B.is_ai_built(e)
    then
      return finish(a, s, "Workshop construction interrupted. Check the site.", say)
    end
    storage.companion_workshop = e
    o.station, o.job, o.stage = e, nil, "preparing"
    return
  end
  if o.job then
    local job = B.get_job(o.job)
    if job and job.state == "running" then
      return
    end
    if job and job.state == "blocked" and next(job.missing) then
      -- Reuse the same partially built job, so already placed parts are not charged twice.
      o.blocked, o.job, o.stage, o.need = o.job, nil, "preparing", B.pending_needs(job)
      return
    end
    if not job or job.state ~= "done" then
      return finish(a, s, "Construction stopped. Check the site, access and inventory.", say)
    end
    if o.line then
      if o.line.target and o.line.target.valid then
        o.line.machines[1].before = o.line.target.products_finished
      end
      o.job, o.stage, o.test_start = nil, "testing", game.tick
      say(
        o.bots and "Blueprint placed. Waiting for construction robots and actual output."
          or "Construction complete. Checking power, feeds and output."
      )
      return
    end
    local report = o.bots and "Blueprint placed. Robots handle construction."
      or "Finished building " .. o.action .. "."
    if o.action == "row" or o.action == "line" then
      report = report .. " Supply the west chests and connect power. Collect " .. o.item .. " on the east."
      if not o.bots then
        storage.companion_outputs = storage.companion_outputs or {}
        local origin = o.build.entities[1]
        for i = 0, o.count - 1 do
          local box = p.surface.find_entity("iron-chest", { origin.x + 6, origin.y + i * 4 })
          if box and box.force == p.force then
            storage.companion_outputs[box.unit_number] = box
          end
        end
      end
    end
    return finish(a, s, report, say)
  end
  if a.mate_error then
    local reason = a.mate_error
    a.mate_error = nil
    local blocked = reason == "supplies inaccessible" or reason == "production site unreachable"
    local full = reason == "inventory_full" or reason == "backpack full"
    if (o.action == "craft" or o.action == "bring") and (reason == "cannot_craft" or blocked or full) then
      local notice = blocked and "I can't reach that source. I'll look for alternatives."
        or full and "Free space in my backpack."
        or "Checking the available craft batch again."
      if o.notice ~= notice then
        say(notice .. " The remaining order is queued.")
      end
      o.stage, o.retry, o.notice, o.missing = "waiting", game.tick + 300, notice, {}
      return
    end
    return finish(a, s, "Work stopped. " .. reason .. ".", say)
  end
  if o.stage == "searching" and game.tick < o.retry then
    return
  end
  if o.departure and not o.arrived then
    return journey(p, s, a, c, say)
  end
  local plan
  if o.stage == "waiting" then
    if o.retry > game.tick then
      return
    end
    plan = S.plan(p, c, o)
    if searching(o, plan, say) then
      return
    end
    if not next(plan.pickup) and next(plan.missing) and msg(plan.missing) == o.notice then
      o.retry = game.tick + 300
      if not o.departure and not o.project then
        follow(a, s)
      end
      return
    end
    interrupt_follow(a)
  end
  if not idle(a) or c.crafting_queue_size > 0 then
    return
  end
  if o.beacons and o.stage == "installing" then
    local report = Beacons.step(p, c, o)
    if report then
      return finish(a, s, report, say)
    end
    return
  end
  if o.gift and (o.stage == "carrying" or o.stage == "handoff") then
    local report = gift(p, c, o, say)
    if report then
      return finish(a, s, report, say)
    end
    return
  end
  if o.circuit or o.recipe_change then
    local report = (o.recipe_change and Recipes or Circuit).step(p, c, o)
    if report then
      return finish(a, s, report, say)
    end
    return
  end
  if o.robot and o.robot.started then
    local report = Robots.step(p, c, o, say)
    if report then
      return finish(a, s, report, say)
    end
    return
  end
  if o.works and o.works.started then
    local report = Civil.step(p, c, o, say)
    if report then
      return finish(a, s, report, say)
    end
    return
  end
  if o.recovery then
    local before = o.stage
    local report = Recovery.step(p, c, o)
    if report then
      return finish(a, s, report, say)
    end
    if o.stage == "handoff" and before ~= o.stage then
      say("Free some backpack slots so I can return your items.")
    end
    return
  end
  if o.stage == "delivering" then
    return finish(a, s, "Delivered " .. (a.mate_delivered or 0) .. " " .. o.item .. ".", say)
  end
  if o.bots then
    local gap = coverage(p, o)
    if not gap then
      return finish(a, s, "No construction robots cover this whole site.", say)
    end
    if next(gap) then
      say("Robot network still needs " .. msg(gap) .. ".")
    end
  else
    plan = plan or S.plan(p, c, o)
    if searching(o, plan, say) then
      return
    end
    o.locked = plan.locked
    if plan.locked then
      local reason = "Queued until research unlocks " .. plan.locked .. "."
      if o.notice ~= reason then
        say(reason)
      end
      o.stage, o.retry, o.notice, o.missing = "waiting", game.tick + 300, reason, {}
      return
    end
    plan = Portable.consider(p, c, o, plan, say)
    S.share(p, c, o, plan, s.queue)
    if o.replan then
      o.replan = nil
      local batches = {}
      for _, task in ipairs(plan.crafts) do
        batches[task.recipe] = (batches[task.recipe] or 0) + task.count
      end
      say(
        ("Updated %d craft requests. Recipe runs: %s. Collect: %s."):format(
          #o.requests,
          msg(batches),
          msg(plan.pickup)
        )
      )
    end
    local item = util.sorted_keys(plan.pickup)[1]
    if item then
      if o.stage ~= "collecting" then
        local source = plan.remote[item]
        local location = source and (" Sources include %s at (%g, %g)."):format(source.name, source.x, source.y)
          or ""
        say("Collecting " .. msg(plan.pickup) .. "." .. location)
      end
      o.stage = "collecting"
      if plan.remote[item] then
        o.supply_trip = true
      end
      pickup(o, item, plan.pickup[item], c, false, nil, plan.routes[item])
      return
    end
    local live_item = util.sorted_keys(plan.producing)[1]
    if live_item then
      local machine = plan.live[live_item]
      if o.collecting_batch ~= live_item then
        say(
          ("Collecting %s as it comes off the line at (%g, %g)."):format(
            live_item,
            machine.position.x,
            machine.position.y
          )
        )
      end
      o.collecting_batch, o.stage, o.supply_trip = live_item, "collecting", true
      return pickup(o, live_item, plan.producing[live_item], c, false, machine)
    end
    if next(plan.missing) then
      if o.robot and o.robot.feed then
        return finish(a, s, "Robot components unavailable. I will check stock later.", say)
      end
      local need = msg(plan.missing)
      if o.notice ~= need then
        say(
          "I still need "
            .. need
            .. ". I'll keep checking. Hand them over with Give missing or type give ITEM COUNT."
        )
      end
      o.stage, o.retry, o.notice, o.missing = "waiting", game.tick + 300, need, plan.missing
      if not o.departure and not o.project then
        follow(a, s)
      end
      return
    end
    -- Bring the actual backpack back within local planning range after a
    -- supply run. Never move a build to the last chest the engineer visited.
    if (o.build or o.refit or o.destination) and util.dist(c.position, o.center) > 48 then
      if o.stage == "returning_parts" then
        return finish(a, s, "I could not get back to the worksite with the parts.", say)
      end
      o.stage = "returning_parts"
      A.enqueue("main", { kind = "goto", mate = true, journey = true, position = o.center, radius = 6 })
      return say(("Bringing the parts back to (%g, %g)."):format(o.center.x, o.center.y))
    end
    local task = plan.crafts[1]
    if task and task.fixed then
      o.cook = task
      o.stage = "manufacturing"
      task.kind, task.mate, task.journey = "mate_manufacture", true, true
      o.supply_trip = true
      say(
        ("Making %s at (%g, %g) using the existing recipe."):format(
          task.recipe,
          task.station.position.x,
          task.station.position.y
        )
      )
      A.enqueue("main", task)
      return
    end
    if task and o.fabricate and (plan.workshop or not o.handcraft) then
      if not o.station then
        if not Lines.valid(p, o) then
          return finish(a, s, "The approved connections changed. Please ask again.", say)
        end
        local workshop = { action = "line", surface = o.surface }
        if inspect(h, p, workshop, { o.station_site }).error then
          return finish(a, s, "Workshop site changed.", say)
        end
        local result = h.build(workshop.build)
        if not result.accepted then
          return finish(a, s, "Workshop placement rejected.", say)
        end
        local work = B.get_job(result.job)
        work.teammate, work.clearance = true, o.station_clearance
        o.job, o.stage = result.job, "workshop"
        return say("Building the powered parts assembler.")
      end
      if o.last_recipe ~= task.recipe then
        o.last_recipe = task.recipe
        say("Manufacturing " .. task.recipe .. " in the parts assembler.")
      end
      task.kind, task.station, task.mate, task.journey = "mate_manufacture", o.station, true, true
      o.stage = "manufacturing"
      A.enqueue("main", task)
      return
    end
    if task and Portable.start(p, c, o, task, say) then
      return
    end
    if task and task.assembly_only then
      return finish(a, s, "This recipe needs a powered workshop. Check parts and clearance.", say)
    end
    if task then
      if o.stage ~= "crafting" then
        say("Crafting the parts.")
      end
      if o.action == "craft" then
        task.allow_partial = true
      end
      o.stage, task.kind, task.mate = "crafting", "craft", true
      A.enqueue("main", task)
      return
    end
  end
  if o.beacons then
    local report = Beacons.step(p, c, o)
    if report then
      return finish(a, s, report, say)
    end
    return
  end
  if o.gift then
    local report = gift(p, c, o, say)
    if report then
      return finish(a, s, report, say)
    end
    return
  end
  if o.robot then
    local report = Robots.step(p, c, o, say)
    if report then
      return finish(a, s, report, say)
    end
    return
  end
  if o.works then
    local report = Civil.step(p, c, o, say)
    if report then
      return finish(a, s, report, say)
    end
    return
  end
  if o.refit then
    local done = Change.advance(p, c, o, say)
    if done then
      return finish(a, s, done, say)
    end
    return
  end
  if o.project then
    local result = Blueprints.build(p, c, o)
    if result == "walk" then
      o.stage = "positioning"
      A.enqueue("main", {
        kind = "goto",
        mate = true,
        journey = true,
        position = o.quality_source and o.quality_source.position or o.target.pos,
        radius = 3,
      })
    else
      if result == "vehicle_data" then
        say("This vehicle carries saved settings. Use a fresh vehicle or place this one yourself.")
      elseif result == "blocked" then
        say("The site is obstructed. I'll retry after the site clears.")
      elseif result == "occupied" or result == "rejected" then
        say(
          (
            result == "occupied" and "Skipped %s at (%g, %g). Site occupied or protected."
            or "Skipped %s at (%g, %g). Placement or settings failed verification."
          ):format(o.target.name, o.target.pos.x, o.target.pos.y)
        )
      end
      o.stage = "assembling"
    end
    return
  end
  if o.site and not current(p, o) then
    return finish(a, s, "The repair is no longer needed or the site changed. No new work started.", say)
  end
  if o.destination then
    o.stage, a.mate_delivered = "delivering", nil
    A.enqueue("main", {
      kind = "mate_delivery",
      mate = true,
      destination = o.destination,
      action = o.action == "optimize" and "refuel" or o.action,
      item = o.item,
      count = o.count,
      journey = true,
    })
    return
  end
  if o.action == "kit" then
    return finish(a, s, "Packed my workshop. " .. msg(o.need) .. ".", say)
  end
  if o.requests then
    return finish(a, s, ("Done with %d craft requests. Carrying %s."):format(#o.requests, msg(o.need)), say)
  end
  if not o.build then
    return finish(a, s, "Done. Carrying " .. held(c, o.item) .. " " .. o.item .. ".", say)
  end
  if o.line and not Lines.valid(p, o) then
    return finish(a, s, "The source or power connection changed. Please ask again.", say)
  end
  if
    not o.line
    and (o.action == "line" or o.action == "row")
    and not S.recipe(p.force, o.item, "assembling-machine-1")
  then
    return finish(a, s, "The recipe is no longer available.", say)
  end
  if o.blocked then
    local prev = B.get_job(o.blocked)
    if not prev or prev.state ~= "blocked" then
      return finish(a, s, "Construction interrupted.", say)
    end
    h.job_resume({ id = o.blocked })
    o.stage, o.job, o.blocked = "building", o.blocked, nil
    return say("Resuming construction.")
  end
  local reviewed = o.clearance
  local res = inspect(h, p, o, o.build.entities)
  if res.error then
    return finish(a, s, "The site or research changed. Please choose another placement.", say)
  end
  if o.clearance then
    for _, row in ipairs(o.clearance) do
      if not B.clearance_allowed({ teammate = true, clearance = reviewed }, { row.entity }) then
        return finish(a, s, "An obstacle appeared. Request a new plan before clearing it.", say)
      end
    end
  end
  local result = h.build(o.build)
  if not result.accepted then
    return finish(a, s, "Placement rejected. Check the site.", say)
  end
  o.stage, o.job = "building", result.job
  local build_job = B.get_job(o.job)
  build_job.teammate, build_job.clearance = true, reviewed
  if o.line then
    Lines.start_job(o, B.get_job(o.job))
  end
  say(o.bots and "Sending the blueprint to construction robots." or "Walking to the site and building by hand.")
end

local function run(h, p, say)
  Robots.sample(p)
  local s, c = state(), live()
  local a = storage.agents.main
  if a and a.path_notice and c and c.force == p.force and c.surface == p.surface then
    say(a.path_notice)
    a.path_notice = nil
  end
  if a and a.meet_failed then
    a.meet_failed = nil
    say("I couldn't reach you. Resuming the job.")
  end
  local t = a and (a.task or a.tasks[1])
  if t and t.rendezvous then
    return
  end
  if s and (s.owner ~= p.index or not c or c.surface ~= p.surface or c.force ~= p.force) then
    return
  end
  if storage.agents.main and storage.agents.main.ride and (not s or not s.order) then
    return
  end
  local project = Blueprints.next_order(p)
  local entry
  if s then
    local a = storage.agents.main
    if s.order and s.order.stage == "waiting" and (project or (s.queue and #s.queue > 0)) then
      interrupt_follow(a)
    end
    entry = Queue.schedule(p, s, idle(a) and not a.mate_error and c.crafting_queue_size == 0, project, say)
    if
      not entry
      and not project
      and not s.order
      and not s.returning
      and not a.mate_error
      and c.crafting_queue_size == 0
      and (idle(a) or (t and t.mate_follow and not t.rendezvous))
    then
      local stock = Robots.restock(p, c, s)
      if stock then
        entry = { order = stock }
      end
    end
  elseif project then
    entry = { order = project }
  end
  if entry then
    local o = entry.order
    if entry.resume then
      interrupt_follow(storage.agents.main)
      s.returning = nil
      s.order = o
    else
      local text, started = M.begin(h, p, o, entry.confirmed)
      if started and o.project and o.project.service then
        say("Checking turret connections.")
      elseif started and o.project then
        say(
          (
            o.project.direct and "Building %d parts directly at (%g, %g)."
            or "Helping with %d blueprint placements at (%g, %g)."
          ):format(o.project.total - (o.project.omitted or 0), o.center.x, o.center.y)
        )
      elseif not o.project or not started then
        if not started then
          Goals.note(p.index, o, text)
        end
        say(text)
      end
      s, c = state(), live()
    end
  end
  if not s or p.index ~= s.owner or not c or c.surface ~= p.surface or c.force ~= p.force then
    return
  end
  advance(h, p, s, storage.agents.main, c, say)
end
function M.tick(h, p, say)
  local ok, err = pcall(run, h, p, say)
  if not ok then
    log("[Engineer] " .. tostring(err))
    M.stop(p)
    say("Stopped after a work error. Check factorio-current.log.")
  end
end

function M.progress(p, proposal)
  local s = state()
  local a = storage.agents and storage.agents.main
  local route = a
    and a.entity
    and a.entity.valid
    and a.entity.force == p.force
    and a.entity.surface == p.surface
    and Routes.progress(a)
  if s and s.owner == p.index and s.order then
    local c = live()
    if not c or c.surface ~= p.surface or c.force ~= p.force then
      return {
        title = "Work paused",
        phase = "Waiting for engineer",
        detail = "Return to the same surface and force.",
        path = "",
        blocked = true,
      }
    end
    local result = Progress.describe(s.order, c, storage.agents.main, false)
    if route then
      result.phase, result.detail = route.phase, route.detail
      result.ratio = route.ratio or result.ratio
    end
    local n, running = Queue.count(s)
    if n + running > 0 then
      result.path = ("%d queued, %d verifying   /   "):format(n, running) .. result.path
    end
    return result
  end
  if proposal then
    return Progress.describe(proposal, nil, nil, true)
  end
  if route then
    return route
  end
  if s and s.owner == p.index and s.returning then
    local c = live()
    if c and c.surface == p.surface then
      local dist = util.dist(c.position, p.position)
      return {
        title = "Returning to you",
        phase = "Walking back",
        detail = ("%d tiles away"):format(math.ceil(dist)),
        ratio = math.max(0, 1 - dist / math.max(1, s.returning.distance or dist)),
        path = "Next    Follow",
      }
    end
  end
end
function M.tasks()
  local lines = {}
  for i, t in ipairs(Queue.list(state(), live())) do
    lines[#lines + 1] = ("%d. %s %s%s / %s"):format(
      i,
      t.action,
      t.item or "",
      t.count and " x" .. t.count or "",
      t.remaining and ("%s, %d left"):format(t.stage, t.remaining) or t.stage
    )
  end
  return #lines > 0 and table.concat(lines, "\n") or "No tasks."
end
function M.status()
  local s, c = state(), live()
  if not c then
    return "Off duty"
  end
  if storage.agents.main.ride then
    return "Riding the train"
  end
  if not s then
    return "Idle"
  end
  if not s.order then
    local n, running = Queue.count(s)
    if n + running > 0 then
      return ("%d queued, %d verifying"):format(n, running)
    end
    return s.returning and "Returning" or s.follow and "Following" or "Idle"
  end
  return s.order.action .. " / " .. s.order.stage
end
function M.supplies(p, items)
  return S.supplies(p, live(), items)
end
function M.floor(p, items)
  local choices, n, boiler = Opportunities.scan(p)
  local result =
    { machines = n, dry_boiler = boiler ~= nil, stock = S.stock(p, items), repairs = {}, networks = {} }
  for i = 1, math.min(12, #choices) do
    local goal = choices[i]
    local inputs = {}
    for _, v in ipairs(goal.inputs) do
      inputs[v.name] = v.amount
    end
    local e = goal.entity
    result.repairs[i] = {
      product = goal.item,
      x = e.position.x,
      y = e.position.y,
      has_output_arm = goal.outlet,
      has_grid = e.electric_network_id ~= nil,
      inputs = inputs,
    }
  end
  for _, network in pairs(p.surface.find_logistic_networks_by_construction_area(p.position, p.force)) do
    local stock = {}
    for _, item in ipairs(items) do
      if S.simple(item) then
        stock[item] = network.get_item_count({ name = item, quality = "normal" })
      end
    end
    result.networks[#result.networks + 1] = {
      construction = network.all_construction_robots,
      available = network.available_construction_robots,
      logistics = network.all_logistic_robots,
      stock = stock,
    }
  end
  return result
end
function M.snapshot()
  local st = state()
  local o = st and st.order
  return {
    available = live() ~= nil,
    connected_lines = true,
    autonomous = true,
    field_repairs = true,
    redesign = true,
    selective_approval = true,
    tasks = Queue.list(st, live()),
    multitask = true,
    train_travel = true,
    infrastructure = true,
    robonet = true,
    delivery = true,
    portable = true,
    beacon_modules = true,
    rendezvous = true,
    shared_crafting = true,
    riding = storage.agents.main and storage.agents.main.ride ~= nil or false,
    immortal = true,
    recovery = true,
    site_x = o and o.site and o.center.x,
    site_y = o and o.site and o.center.y,
    action = o and o.action,
    stage = o and o.stage or st and st.returning and "returning" or nil,
    missing = o and o.stage == "waiting" and o.missing,
  }
end
return M
