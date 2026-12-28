local Track = require("modules.railway")
local Power = require("modules.line_routes")
local Factory = require("modules.factory_state")
local util = require("modules.util")
local T = {}
local ores = { ["iron-ore"] = true, ["copper-ore"] = true, stone = true, coal = true }
local function stations(p)
  return p.surface.find_entities_filtered({ type = "train-stop", force = p.force })
end
local function names(p)
  local n = {}
  for _, e in pairs(stations(p)) do
    n[e.backer_name] = (n[e.backer_name] or 0) + 1
  end
  return n
end
local function stop_names(p, w)
  local prefix = ("Engineer %s [%d,%d] "):format(w.item or "rail", w.home.x, w.home.y)
  local used = names(p)
  w.load_name, w.unload_name = prefix .. "load", prefix .. "unload"
  return not used[w.load_name] and not used[w.unload_name]
end
local function usable(e, p)
  return e and e.valid and e.force == p.force and e.surface == p.surface and not e.to_be_deconstructed()
end
local function idle(t)
  if
    not (
      t
      and t.valid
      and t.manual_mode
      and t.speed == 0
      and #t.passengers == 0
      and (t.group or "") == ""
      and t.get_schedule().interrupt_count == 0
    )
  then
    return false
  end
  for _, e in pairs(t.locomotives.front_movers) do
    if e.get_driver() then
      return false
    end
  end
  for _, e in pairs(t.locomotives.back_movers) do
    if e.get_driver() then
      return false
    end
  end
  return true
end
function T.overview(p, a)
  local used, rows = names(p), {}
  for _, e in pairs(p.surface.find_entities_filtered({ type = { "train-stop", "locomotive" }, force = p.force })) do
    local q = e.position
    if not a.x or util.dist(q, a) <= 64 then
      local r = { x = q.x, y = q.y, name = e.type }
      if e.type == "train-stop" then
        r.connected, r.unique = e.connected_rail ~= nil, used[e.backer_name] == 1
      else
        r.manual = e.train.manual_mode
        r.available = idle(e.train)
        r.cars = #e.train.carriages
        r.stops = e.train.schedule and #e.train.schedule.records or 0
      end
      rows[#rows + 1] = r
    end
  end
  local result = { total = #rows, rows = {} }
  for i = (a.offset or 0) + 1, math.min((a.offset or 0) + 32, #rows) do
    table.insert(result.rows, rows[i])
  end
  return result
end
local function same_stops(p, w)
  if
    not usable(w.load, p)
    or not usable(w.unload, p)
    or not w.load.connected_rail
    or not w.unload.connected_rail
  then
    return false
  end
  local used = names(p)
  return w.load_name ~= w.unload_name
    and used[w.load_name] == 1
    and used[w.unload_name] == 1
    and w.load.backer_name == w.load_name
    and w.unload.backer_name == w.unload_name
end
function T.unchanged(p, w, zones)
  return usable(w.loco, p)
    and idle(w.train)
    and w.loco.train == w.train
    and w.loco.position.x == w.at.x
    and w.loco.position.y == w.at.y
    and w.train.get_schedule().tick_of_last_schedule_change == w.revision
    and helpers.table_to_json(w.train.schedule or {}) == w.old
    and same_stops(p, w)
    and w.load.connected_rail == w.load_rail
    and w.unload.connected_rail == w.unload_rail
    and not Factory.protected(w.loco, zones)
    and not Factory.protected(w.load, zones)
    and not Factory.protected(w.unload, zones)
end
function T.schedule(p, a, zones)
  local function entity(kind, x, y)
    local list =
      p.surface.find_entities_filtered({ position = { x, y }, radius = 1.5, force = p.force, type = kind })
    if #list == 1 then
      return list[1]
    end
  end
  local loco = entity("locomotive", a.x, a.y)
  local load = entity("train-stop", a.load_x, a.load_y)
  local unload = entity("train-stop", a.unload_x, a.unload_y)
  if not loco or not load or not unload or not idle(loco.train) then
    return nil, "train_changed"
  end
  local t = loco.train
  local w = {
    rows = {},
    loco = loco,
    at = loco.position,
    train = t,
    load = load,
    unload = unload,
    load_name = load.backer_name,
    unload_name = unload.backer_name,
    load_rail = load.connected_rail,
    unload_rail = unload.connected_rail,
    revision = t.get_schedule().tick_of_last_schedule_change,
    old = helpers.table_to_json(t.schedule or {}),
  }
  if not T.unchanged(p, w, zones) then
    return nil, "train_changed"
  end
  w.description = ("Replace the schedule at (%g, %g) and switch to automatic. Load at (%g, %g) until full, unload at (%g, %g) until empty."):format(
    w.at.x,
    w.at.y,
    load.position.x,
    load.position.y,
    unload.position.x,
    unload.position.y
  )
  return w
end
local function candidates(p, a, base)
  local list, seen = {}, {}
  local function add(q)
    local k = math.floor(q.x / 6) .. ":" .. math.floor(q.y / 6)
    if not seen[k] then
      list[#list + 1] = { x = q.x, y = q.y, dist = util.dist(q, a.x and a or base) }
      seen[k] = true
    end
  end
  local s = p.surface
  if a.x then
    for _, e in
      pairs(s.find_entities_filtered({ name = a.item, type = "resource", position = { a.x, a.y }, radius = 20 }))
    do
      local q = e.position
      if p.force.is_chunk_charted(s, { math.floor(q.x / 32), math.floor(q.y / 32) }) then
        add(q)
      end
    end
  else
    -- Probe charted chunks first. Avoid materializing every ore entity on the map.
    for c in s.get_chunks() do
      local x, y = c.x * 32, c.y * 32
      local q = { x = x + 16, y = y + 16 }
      local dist = util.dist(base, q)
      if
        dist >= 52
        and dist <= 3000
        and p.force.is_chunk_charted(s, c)
        and s.count_entities_filtered({
            area = { { x, y }, { x + 32, y + 32 } },
            name = a.item,
            type = "resource",
            limit = 8,
          })
          >= 8
      then
        add(q)
      end
    end
  end
  table.sort(list, function(l, r)
    return l.dist < r.dist
  end)
  if a.x then
    return list
  end
  local chunks = list
  list, seen = {}, {}
  for i = 1, math.min(10, #chunks) do
    local q = chunks[i]
    for _, e in
      pairs(s.find_entities_filtered({
        area = { { q.x - 16, q.y - 16 }, { q.x + 16, q.y + 16 } },
        type = "resource",
        name = a.item,
      }))
    do
      add(e.position)
    end
  end
  table.sort(list, function(l, r)
    return l.dist < r.dist
  end)
  -- Sample distinct explored areas before trying every nearby tile of the
  -- same patch. A crowded starter mine should not exhaust the route budget.
  local first, rest, areas = {}, {}, {}
  for _, point in ipairs(list) do
    local area = math.floor(point.x / 32) .. ":" .. math.floor(point.y / 32)
    if not areas[area] then
      first[#first + 1], areas[area] = point, true
    else
      rest[#rest + 1] = point
    end
  end
  for _, point in ipairs(rest) do
    first[#first + 1] = point
  end
  return first
end
function T.deposit(p, row, item)
  local found = false
  local x, y = row.position.x, row.position.y
  for _, e in
    pairs(p.surface.find_entities_filtered({
      type = "resource",
      area = { { x - 2.45, y - 2.45 }, { x + 2.45, y + 2.45 } },
    }))
  do
    if e.name == item then
      found = true
    elseif e.prototype.resource_category == "basic-solid" then
      return false
    end
  end
  return found
end
local function depot(p, g, target, item, offset, swap, along)
  local d, e, _, minor = Track.axes(g.position, target)
  local first, last = d, minor < 34 and d or e
  if swap then
    first, last = e, d
  end
  local b = Track.snap(target, last, 10, -4.5)
  local a = Track.snap(g.position, first, -10 + along, offset)
  if first == last then
    if first % 8 == 0 then
      a.x = b.x
    else
      a.y = b.y
    end
  end
  local w = Track.layout(a, b, item, swap)
  if not w or w.first ~= first or w.last ~= last then
    return
  end
  local max = math.min(29, g.prototype.get_max_wire_distance(g.quality))
  for i = #w.rows, 1, -1 do
    local row = w.rows[i]
    if row.name == "big-electric-pole" then
      if util.dist(g.position, row.position) > max then
        return
      end
      break
    end
  end
  for _, row in ipairs(w.rows) do
    if row.name == "electric-mining-drill" and not T.deposit(p, row, item) then
      return
    end
  end
  w.grid = g
  return w
end
function T.plan(p, a, test)
  if a.action == "rail" then
    local home = Track.snap(a, 0, 0, 0)
    local mine = Track.snap({ x = a.end_x, y = a.end_y }, 0, 0, 0)
    for _, swap in ipairs({ false, true }) do
      local w = Track.layout(home, mine, nil, swap)
      if w and test(w, true) and stop_names(p, w) then
        w.description = ("Build a dedicated two-way track with stops and paired signals from (%d, %d) to (%d, %d)."):format(
          home.x,
          home.y,
          mine.x,
          mine.y
        )
        return w
      end
    end
    return nil, "rail_route"
  end
  if not ores[a.item] then
    return nil, "item"
  end
  local base = a.base_x and { x = a.base_x, y = a.base_y } or p.position
  local grids = {}
  for _, g in
    pairs(
      p.surface.find_entities_filtered({ position = base, radius = 48, type = "electric-pole", force = p.force })
    )
  do
    if Power.powered(g) and not g.to_be_deconstructed() then
      grids[#grids + 1] = g
    end
  end
  if #grids == 0 then
    return nil, "grid"
  end
  table.sort(grids, function(l, r)
    return util.dist(l.position, base) < util.dist(r.position, base)
  end)
  local points = candidates(p, a, base)
  if #points == 0 then
    return nil, "ore"
  end
  local best, tries, checks = nil, 0, 0
  for _, along in ipairs({ 0, 6, -6 }) do
    for _, offset in ipairs({ 4, -10, 8, -14 }) do
      for j = 1, math.min(#grids, 8) do
        for i = 1, math.min(#points, 12) do
          for _, swap in ipairs({ false, true }) do
            tries = tries + 1
            local w = depot(p, grids[j], points[i], a.item, offset, swap, along)
            if w then
              checks = checks + 1
              if test(w, true) and stop_names(p, w) then
                w.description = ("Ship %s from (%d, %d) to (%d, %d). Build a powered mine, two stations, paired signals, two locomotives, one wagon and two output chests. Check the first delivery."):format(
                  a.item,
                  w.mine.x,
                  w.mine.y,
                  w.home.x,
                  w.home.y
                )
                if #w.clear == 0 then
                  return w
                end
                if not best or #w.clear < #best.clear then
                  best = w
                end
              end
            end
            if tries >= 256 or checks >= 48 then
              return best, "rail_route"
            end
          end
        end
      end
    end
  end
  return best, "rail_route"
end
local function run(w)
  local condition = w.item
      and {
        type = "item_count",
        compare_type = "and",
        condition = { first_signal = { type = "item", name = w.item }, comparator = ">", constant = 19 },
      }
    or { type = "full", compare_type = "and" }
  w.train.schedule = {
    current = 1,
    records = {
      { station = w.load_name, wait_conditions = { condition } },
      { station = w.unload_name, wait_conditions = { { type = "empty", compare_type = "and" } } },
    },
  }
  w.train.manual_mode = false
end
function T.launch(p, w)
  if not same_stops(p, w) or not idle(w.train) then
    return "Train or station changed. I left the schedule alone."
  end
  if not w.item then
    run(w)
    return "Replaced the reviewed schedule. The train is in automatic mode. Check its route and fuel."
  end
  local t = w.train
  if #t.carriages ~= 3 or not usable(w.grid, p) then
    return "Check train coupling and the original power connection."
  end
  w.outputs = {}
  for _, row in ipairs(w.rows) do
    local e = row.entity
    if not usable(e, p) then
      return "Construction changed before dispatch."
    end
    if e.type == "locomotive" or e.type == "cargo-wagon" then
      if e.train ~= t then
        return "Check the couplings. I did not start the train."
      end
    elseif row.output then
      if not e.get_inventory(defines.inventory.chest).is_empty() then
        return "Empty the output chests before commissioning."
      end
      table.insert(w.outputs, e)
    elseif
      (e.type == "mining-drill" or e.type == "inserter")
      and (not e.electric_network_id or e.electric_network_id ~= w.grid.electric_network_id)
    then
      return ("Power connection missing at (%g, %g). Check poles."):format(e.position.x, e.position.y)
    end
  end
  run(w)
  w.dispatched = game.tick
end
function T.verify(w)
  local t = w.train
  if not t.valid or t.manual_mode or not w.load.valid or not w.unload.valid then
    return "Train service changed before I could confirm a delivery."
  end
  if t.station == w.load then
    w.reached = true
  end
  if w.reached and t.get_item_count(w.item) > 0 then
    w.loaded = true
  end
  if w.loaded and t.station == w.unload then
    w.arrived = true
  end
  for _, chest in ipairs(w.outputs) do
    if not chest.valid then
      return "An output chest is gone."
    end
    if w.arrived and chest.get_item_count(w.item) > 0 then
      return ("Delivered %s to (%g, %g). Shuttle running. Each engine started with 50 coal. Refill before it runs out."):format(
        w.item,
        chest.position.x,
        chest.position.y
      )
    end
  end
  if
    (game.tick - w.dispatched > 180 and t.state == defines.train_state.no_path)
    or game.tick - w.dispatched > 36000
  then
    return "Could not verify delivery. Check rail continuity, signals, the power grid, fuel and ore buffers."
  end
end
return T
