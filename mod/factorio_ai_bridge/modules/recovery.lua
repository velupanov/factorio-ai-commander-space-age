-- Move the original stacks twice, including armor grids, durability, item
-- metadata and quality. Never mine the body or copy its contents.
local F = require("modules.factory_state")
local Scanner = require("modules.scanner")
local util = require("modules.util")
local A = require("modules.agent_controller")
local R = {}
local function accessible(p, e)
  return e.valid
    and e.surface == p.surface
    and F.ours(e, p.force)
    and F.allowed(e)
    and not F.protected(e, Scanner.read_map_tags({ surface = p.surface.name }).no_ai)
end
function R.pause(p, o)
  if o and o.recovery and #o.cargo > 0 then
    storage.companion_return =
      { owner = p.index, surface = o.surface, body = o.recovery, center = o.center, cargo = o.cargo }
  end
end
function R.prepare(p, c, o, args)
  local late = storage.companion_return
  if late and late.owner == p.index and late.surface == p.surface.name and #late.cargo > 0 then
    o.recovery, o.need, o.center, o.supply_trip, o.cargo = late.body, {}, late.center, true, late.cargo
    o.description = "Return the recovered stacks still in my backpack."
    return o, {}
  end
  local best, d
  local origin = c and c.position or p.position
  local exact = args.x ~= nil or args.y ~= nil
  if exact then
    if type(args.x) ~= "number" or type(args.y) ~= "number" then
      return nil, { error = "range" }
    end
    origin = { x = args.x, y = args.y }
  end
  for _, e in pairs(p.surface.find_entities_filtered({ type = "character-corpse" })) do
    if accessible(p, e) then
      local dist = util.dist(origin, e.position)
      local inv = e.get_inventory(defines.inventory.character_corpse)
      if inv and not inv.is_empty() and (not exact or dist < 3) and (not d or dist < d) then
        best, d = e, dist
      end
    end
  end
  if not best then
    return nil, { error = "corpse" }
  end
  o.recovery, o.need, o.center, o.supply_trip, o.cargo = best, {}, best.position, true, {}
  o.description = ("Recover the items at (%g, %g) and bring them back to you."):format(o.center.x, o.center.y)
  return o, { x = o.center.x, y = o.center.y }
end
function R.step(p, c, o)
  local returning = #o.cargo > 0
  local target = returning and ((p.character and p.character.valid and p.character.position) or p.position)
    or o.center
  local inv = c.get_main_inventory()
  if not returning and not accessible(p, o.recovery) then
    return "The body is gone or no longer accessible."
  end
  if util.dist(c.position, target) > math.min(5, c.reach_distance) then
    o.stage = returning and "carrying" or "recovering"
    A.enqueue("main", { kind = "goto", mate = true, journey = true, position = target, radius = 4 })
    return
  end
  if not returning then
    local body = o.recovery.get_inventory(defines.inventory.character_corpse)
    if not body or body.is_empty() then
      return "The body is already empty."
    end
    for i = 1, #body do
      if not body.valid then
        break
      end
      if body[i].valid_for_read then
        local dest, index = inv.find_empty_stack()
        if not dest then
          break
        end
        if dest.transfer_stack(body[i]) then
          o.cargo[#o.cargo + 1] = {
            index = index,
            name = dest.name,
            quality = dest.quality.name,
            count = dest.count,
            number = dest.item_number,
          }
        end
      end
    end
    F.changed(o.recovery)
    if #o.cargo == 0 then
      return "No free slots in my backpack to recover items."
    end
    o.stage = "carrying"
    return
  end
  if
    not p.character
    or not p.character.valid
    or p.character.surface ~= c.surface
    or util.dist(c.position, p.character.position) > c.reach_distance
  then
    o.stage = "carrying"
    return
  end
  local dest = p.get_main_inventory()
  for i = #o.cargo, 1, -1 do
    local record = o.cargo[i]
    local stack = inv[record.index]
    if
      stack
      and stack.valid_for_read
      and stack.name == record.name
      and stack.quality.name == record.quality
      and stack.item_number == record.number
    then
      local slot = dest.find_empty_stack(stack.name)
      if not slot or not slot.transfer_stack(stack, math.min(record.count, stack.count)) then
        o.stage = "handoff"
        return
      end
      o.delivered = (o.delivered or 0) + 1
    end
    table.remove(o.cargo, i)
  end
  if storage.companion_return and storage.companion_return.cargo == o.cargo then
    storage.companion_return = nil
  end
  if accessible(p, o.recovery) and not o.recovery.get_inventory(defines.inventory.character_corpse).is_empty() then
    o.stage = "recovering"
    return
  end
  return ("Returned %d recovered stacks to your backpack."):format(o.delivered or 0)
end
return R
