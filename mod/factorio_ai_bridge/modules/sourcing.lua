-- Compare legal plans in game seconds. Distances are estimates. The
-- controller still checks reach, power, reservations and real inventory.
local util = require("modules.util")
local F = require("modules.factory_state")
local Scanner = require("modules.scanner")
local Q = {}

function Q.trip(c, goal, place)
  local reach = math.max(0, c.reach_distance - 1)
  local speed = math.max(1, c.character_running_speed * 60)
  local there = math.max(0, util.dist(c.position, place) - reach)
  local after = math.max(0, util.dist(place, goal) - reach)
  return math.max(0, there + after - util.dist(c.position, goal)) / speed
end

function Q.new(p, c, o, sites, origin, seen)
  return {
    p = p,
    c = c,
    goal = o.center or p.position,
    sites = sites,
    origin = origin,
    seen = seen,
    avoid = {},
    stock = {},
    zones = Scanner.read_map_tags({ surface = p.surface.name }).no_ai,
  }
end

function Q.indexed(p, source, item)
  local list, scanning = F.sources(p, source, item)
  if source == "collect" then
    for _, e in pairs(storage.companion_outputs or {}) do
      if e.valid and e.surface == p.surface and e.force == p.force then
        list[#list + 1] = e
      end
    end
  end
  return list, scanning
end

local function sources(q, o, name, visible, available, needed)
  if q.stock[name] and (q.stock[name].full or q.stock[name].total >= needed) then
    return q.stock[name]
  end
  local options = { total = 0 }
  local seen = {}
  local function add(e, group)
    if seen[e] or not visible(e, o, q.zones) then
      return
    end
    seen[e] = true
    local n = available(e, o, name)
    if n > 0 then
      options.total = options.total + n
      options[#options + 1] =
        { entity = e, n = n, group = group, seconds = Q.trip(q.c, q.goal, e.position) + 0.25 }
    end
  end
  for _, e in ipairs(q.sites) do
    add(e, "site")
  end
  for _, e in ipairs(q.origin) do
    add(e, "home")
  end
  -- A local bill needs no traversal of every belt on the map.
  if options.total < needed or util.dist(q.c.position, q.goal) > (o.radius or 48) then
    local list, scanning = Q.indexed(q.p, o.source, name)
    options.full, options.scanning = true, scanning
    for _, e in ipairs(list) do
      if not q.seen[e.unit_number or e] then
        add(e, "remote")
      end
    end
  end
  table.sort(options, function(a, b)
    if a.seconds ~= b.seconds then
      return a.seconds < b.seconds
    end
    if a.n ~= b.n then
      return a.n > b.n
    end
    return (a.entity.unit_number or 0) < (b.entity.unit_number or 0)
  end)
  q.stock[name] = options
  return options
end

function Q.reserve(q, plan, o, name, n, packing, visible, available, live)
  if q.avoid[name] then
    return n
  end
  local skip = plan.pickup[name] or 0
  local options = sources(q, o, name, visible, available, n + skip)
  for _, v in ipairs(options) do
    local take = math.min(n, math.max(0, v.n - skip))
    skip = math.max(0, skip - v.n)
    if take > 0 then
      -- A nearby stack may cover only part of the order. Reprice the
      -- remainder before reserving another, possibly distant stack.
      if live and Q.active_time(q, live, name, n) < v.seconds then
        return n
      end
      local e = v.entity
      local home = packing and v.group ~= "site"
      if home then
        plan.pack[name] = (plan.pack[name] or 0) + take
      end
      if v.group == "remote" and not plan.remote[name] then
        plan.remote[name] = { name = e.name, x = e.position.x, y = e.position.y, count = v.n }
      end
      local pickup = plan.routes[name]
      if not pickup or (home and not pickup.home) then
        plan.routes[name] = { entity = e, count = take, home = home, seconds = v.seconds }
      elseif pickup.entity == e then
        pickup.count = pickup.count + take
      end
      plan.pickup[name] = (plan.pickup[name] or 0) + take
      plan.eta = plan.eta + v.seconds
      plan.compare[name] = (plan.compare[name] or 0) + v.seconds
      n = n - take
      if n == 0 then
        break
      end
    end
  end
  if n > 0 and options.scanning then
    plan.searching = true
  end
  return n
end

function Q.station(q, e, r, runs)
  local duration = r.energy / math.max(0.01, e.crafting_speed)
  return Q.trip(q.c, q.goal, e.position) + runs * duration + 0.5
end
function Q.active_time(q, e, name, n)
  local r = e.get_recipe()
  local produced = 1
  for _, v in pairs(r.products) do
    if v.name == name then
      produced = v.amount or 1
    end
  end
  return Q.station(q, e, r, math.max(0, math.ceil(n / produced) - e.crafting_progress))
end
function Q.active(q, plan, e, name, n)
  local seconds = Q.active_time(q, e, name, n)
  plan.compare[name] = (plan.compare[name] or 0) + seconds
  plan.eta = plan.eta + seconds
end
function Q.method(q, o, name, n, recipe, station)
  if o.fabricate then
    local site = o.station_site
    local r, yield = recipe(q.p.force, name, site.n)
    if not r then
      return nil, math.huge
    end
    local rate = o.station and o.station.valid and o.station.crafting_speed
      or prototypes.entity[site.n].get_crafting_speed("normal")
    return nil, math.ceil(n / yield) * r.energy / math.max(0.01, rate)
  end
  local r, yield = recipe(q.p.force, name, "character")
  local seconds = math.huge
  if r then
    seconds = r.energy * math.ceil(n / yield) / math.max(0.01, q.c.crafting_speed)
  end
  if
    o.portable_rate
    and not name:find("assembling-machine", 1, true)
    and not name:find("speed-module", 1, true)
  then
    local a, amount = recipe(q.p.force, name, o.portable_machine)
    if a then
      local time = math.ceil(math.ceil(n / amount) / o.portable_size) * a.energy / o.portable_rate
      if time < seconds then
        seconds = time
      end
    end
  end
  if station then
    local a, amount = recipe(q.p.force, name, station.name)
    local time = Q.station(q, station, a, math.ceil(n / amount))
    if time <= seconds then
      return station, time
    end
  end
  return nil, seconds
end

-- Re-run the same shared inventory ledger for the alternative. Reject any
-- faster-looking plan that lacks the ingredients of another requested item.
function Q.compare(q, o, recipe, build)
  local best = build()
  local tried = {}
  while true do
    local candidate, cost
    for _, name in ipairs(util.sorted_keys(best.compare)) do
      if
        not tried[name]
        and (not cost or best.compare[name] > cost)
        and (
          recipe(q.p.force, name, "character")
          or recipe(q.p.force, name, o.portable_machine or "assembling-machine-1")
        )
      then
        candidate, cost = name, best.compare[name]
      end
    end
    if not candidate then
      return best
    end
    tried[candidate] = true
    q.avoid[candidate] = true
    local trial = build()
    if
      not trial.searching
      and not next(trial.missing)
      and not trial.locked
      and (trial.eta < best.eta or next(best.missing))
    then
      best = trial
    else
      q.avoid[candidate] = nil
    end
  end
end
return Q
