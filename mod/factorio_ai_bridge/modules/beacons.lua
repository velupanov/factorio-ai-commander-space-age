-- Reserve empty slots on specific beacons. Never replace a module.
local A = require("modules.agent_controller")
local F = require("modules.factory_state")
local Scanner = require("modules.scanner")
local S = require("modules.materials")
local util = require("modules.util")
local M = {}
local function zones(p)
  return Scanner.read_map_tags({ surface = p.surface.name }).no_ai
end
local function room(p, e, item, excluded)
  if
    not (e.valid and e.surface == p.surface and e.force == p.force)
    or e.to_be_deconstructed()
    or e.to_be_upgraded()
    or F.protected(e, excluded)
  then
    return 0
  end
  local inv = e.get_module_inventory()
  if not inv or not inv.can_insert({ name = item, count = 1, quality = "normal" }) then
    return 0
  end
  return math.min(inv.count_empty_stacks(), inv.get_insertable_count({ name = item, quality = "normal" }))
end
local function contents(e)
  local inv = e.get_module_inventory()
  local slots = {}
  for i = 1, #inv do
    local m = inv[i]
    slots[i] = m.valid_for_read and m.name .. "/" .. m.quality.name or "-"
  end
  return table.concat(slots, "|")
end
function M.prepare(p, c, o, a)
  if
    type(a.item) ~= "string"
    or not prototypes.item[a.item]
    or prototypes.item[a.item].type ~= "module"
    or type(a.count) ~= "number"
    or a.count < 1
    or a.count > 500
    or a.count % 1 ~= 0
  then
    return nil, { error = "item" }
  end
  local exact = a.x ~= nil or a.y ~= nil
  if
    exact
    and not (
      type(a.x) == "number"
      and type(a.y) == "number"
      and math.abs(a.x) < 1000000
      and math.abs(a.y) < 1000000
    )
  then
    return nil, { error = "range" }
  end
  local query = { type = "beacon", force = p.force }
  if exact then
    query.position = { a.x, a.y }
    query.radius = 1.5
  end
  local all = p.surface.find_entities_filtered(query)
  if exact and #all ~= 1 then
    return nil, { error = "beacon_slots" }
  end
  table.sort(all, function(l, r)
    local x, y = util.dist(l.position, p.position), util.dist(r.position, p.position)
    if x == y then
      return l.unit_number < r.unit_number
    end
    return x < y
  end)
  local excluded = zones(p)
  local targets, places = {}, {}
  local left = a.count
  for _, e in ipairs(all) do
    local n = math.min(left, room(p, e, a.item, excluded))
    if n > 0 then
      local q = e.position
      targets[#targets + 1] = { entity = e, position = q, before = contents(e), count = n }
      places[#places + 1] = ("%d at (%g, %g)"):format(n, q.x, q.y)
      left = left - n
      if left == 0 then
        break
      end
    end
  end
  if left > 0 then
    return nil, { error = "beacon_slots", slots = a.count - left }
  end
  o.beacons, o.review, o.item, o.count = targets, true, a.item, a.count
  o.need, o.center, o.source = { [a.item] = a.count }, targets[1].position, "factory"
  o.description = ("Install %d %s into empty beacon slots. %s. Keep existing modules."):format(
    a.count,
    a.item,
    table.concat(places, ", ")
  )
  local plan = S.plan(p, c, o)
  o.missing = plan.missing
  if next(plan.missing) then
    o.description = o.description .. " Still needed: " .. S.list(plan.missing) .. "."
  end
  return o,
    {
      need = o.need,
      missing = o.missing,
      pickup = plan.pickup,
      targets = #targets,
      review_reasons = { "beacon" },
      x = o.center.x,
      y = o.center.y,
    }
end
function M.current(p, o)
  local excluded = zones(p)
  for i = o.next_beacon or 1, #o.beacons do
    local row = o.beacons[i]
    local e = row.entity
    if
      room(p, e, o.item, excluded) < row.count
      or contents(e) ~= row.before
      or e.position.x ~= row.position.x
      or e.position.y ~= row.position.y
    then
      return false
    end
  end
  return true
end
function M.step(p, c, o)
  local i = o.next_beacon or 1
  local row = o.beacons[i]
  if not row then
    return ("Installed %d %s in %d beacons."):format(o.count, o.item, #o.beacons)
  end
  if not M.current(p, o) then
    return "Beacon slots changed. I kept the remaining modules. Review again."
  end
  o.stage = "installing"
  if util.dist(c.position, row.position) > math.min(6, c.reach_distance) then
    A.enqueue("main", { kind = "goto", mate = true, journey = true, position = row.position, radius = 4 })
    return
  end
  local moved = S.transfer(c.get_main_inventory(), row.entity.get_module_inventory(), o.item, row.count)
  if moved ~= row.count then
    return "Module transfer interrupted. I left existing modules intact."
  end
  o.next_beacon = i + 1
end
return M
