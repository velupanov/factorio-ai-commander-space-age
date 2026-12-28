-- Physical construction of game-generated plans. No caller-supplied entities.
local A = require("modules.agent_controller")
local Builder = require("modules.builder")
local S = require("modules.materials")
local F = require("modules.factory_state")
local Scanner = require("modules.scanner")
local T = require("modules.freight")
local D = require("modules.fortification")
local util = require("modules.util")
local C = {}
local function zones(p)
  return Scanner.read_map_tags({ surface = p.surface.name }).no_ai
end
local function number(n)
  return type(n) == "number" and math.abs(n) < 1000000
end
local function pair(x, y)
  return number(x) and number(y)
end
local function valid(a)
  if (a.x ~= nil or a.y ~= nil) and not pair(a.x, a.y) then
    return false
  end
  if (a.base_x ~= nil or a.base_y ~= nil) and not pair(a.base_x, a.base_y) then
    return false
  end
  if a.action == "schedule" then
    return a.x and pair(a.load_x, a.load_y) and pair(a.unload_x, a.unload_y)
  end
  if a.action == "rail" then
    return a.x and pair(a.end_x, a.end_y)
  end
  return a.action == "freight" or a.action == "fortify"
end
local train = { locomotive = true, ["cargo-wagon"] = true }
local special = { ["rail-signal"] = true, ["train-stop"] = true }
local rail_types = {
  "straight-rail",
  "half-diagonal-rail",
  "curved-rail-a",
  "curved-rail-b",
  "legacy-straight-rail",
  "legacy-curved-rail",
  "rail-ramp",
}
local function protected(p, row, excluded)
  local q = row.position
  local r = row.half
  for i = math.floor((q.x - r) / 32), math.floor((q.x + r) / 32) do
    for j = math.floor((q.y - r) / 32), math.floor((q.y + r) / 32) do
      if not p.force.is_chunk_charted(p.surface, { i, j }) then
        return true
      end
    end
  end
  for _, zone in pairs(excluded) do
    local b = zone.box
    if q.x + r >= b[1] and q.y + r >= b[2] and q.x - r < b[3] and q.y - r < b[4] then
      return true
    end
  end
  return p.surface.count_entities_filtered({
    area = { { q.x - r, q.y - r }, { q.x + r, q.y + r } },
    type = { "entity-ghost", "tile-ghost", "character-corpse" },
    limit = 1,
  }) > 0
end
local function can_place(p, row)
  return p.surface.can_place_entity({
    name = row.name,
    position = row.position,
    force = p.force,
    direction = row.direction,
    build_check_type = defines.build_check_type.manual,
  })
end
local function preflight(p, w, allow_clear, excluded)
  w.clear = {}
  local seen = {}
  for _, row in ipairs(w.rows) do
    local q, proto = row.position, prototypes.entity[row.name]
    if not proto then
      return false
    end
    row.half = math.max(proto.tile_width, proto.tile_height) / 2 - 0.03
    if protected(p, row, excluded) then
      return false
    end
    if
      row.phase == "Lay track"
      and p.surface.count_entities_filtered({ position = q, radius = 5, type = rail_types, limit = 1 }) > 0
    then
      return false
    end
    -- Rolling stock and signals require the new track. Reserve their site now,
    -- then ask the engine again when the track actually exists.
    local attached = special[row.name] or train[row.name]
    if not train[row.name] and (attached or not can_place(p, row)) then
      -- Manual placement rejects a tree even with forced=true. Only the
      -- builder's separate terrain and obstacle check can propose removal.
      if not attached then
        local spec = { name = row.name, pos = q, dir = row.direction }
        if not allow_clear or Builder.classify(p.surface, p.force, spec, "physical", 0) ~= "clearable" then
          return false
        end
      end
      local r = row.half
      local obstacle = false
      for _, e in
        pairs(p.surface.find_entities_filtered({ area = { { q.x - r, q.y - r }, { q.x + r, q.y + r } } }))
      do
        if
          allow_clear
          and (e.type == "tree" or e.type == "simple-entity")
          and e.force.name == "neutral"
          and e.minable
          and not F.protected(e, excluded)
        then
          obstacle = true
          if not seen[e] then
            local clear = { entity = e, position = e.position, name = e.name }
            seen[e] = true
            w.clear[#w.clear + 1] = clear
            row.clear = row.clear or {}
            row.clear[#row.clear + 1] = clear
          end
        elseif
          e.type ~= "resource"
          and e.type ~= "character"
          and e.type ~= "corpse"
          and e.type ~= "item-entity"
        then
          return false
        end
      end
      if not attached and not obstacle then
        return false
      end
      if attached and p.surface.get_tile(q).collides_with("water_tile") then
        return false
      end
    end
  end
  return true
end
function C.read(p, cmd, a)
  if not valid({ action = "fortify", x = a.x, y = a.y }) then
    return { error = "range" }
  end
  if cmd == "defense_scan" then
    return D.scan(p, a)
  end
  if type(a.offset or 0) ~= "number" or (a.offset or 0) < 0 or (a.offset or 0) % 1 ~= 0 then
    return { error = "range" }
  end
  return T.overview(p, a)
end
function C.mark(p, a)
  if not valid(a) then
    return { error = "range" }
  end
  local excluded = zones(p)
  local w, why = D.plan(p, a, function(plan)
    return preflight(p, plan, false, excluded)
  end)
  if not w then
    return { error = why }
  end
  local res = D.stamp(p, w, a.op)
  if not res.started then
    return res
  end
  res.need = { ["stone-wall"] = 16, ["gun-turret"] = 2, [w.ammo] = 20 }
  local message = res.marked and ("Marked %d of 18 structures at (%g, %g)."):format(res.marked, res.x, res.y)
    or "No ghosts placed."
  return res,
    message .. (res.copied and " Blueprint on cursor." or "") .. " Supply 10 " .. w.ammo .. " per turret."
end
function C.prepare(p, c, o, a)
  if not valid(a) or (a.op and a.op ~= "build") then
    return nil, { error = "item" }
  end
  local excluded = zones(p)
  local function test(w, clear)
    return preflight(p, w, clear, excluded)
  end
  local w, why
  if a.action == "fortify" then
    w, why = D.plan(p, a, test)
  elseif a.action == "schedule" then
    w, why = T.schedule(p, a, excluded)
  else
    w, why = T.plan(p, a, test)
  end
  if not w then
    return nil, { error = why }
  end
  o.works, o.need, o.description, o.item = w, {}, w.description, w.item
  local function need(item, count)
    o.need[item] = (o.need[item] or 0) + count
  end
  for _, row in ipairs(w.rows) do
    row.item, row.count = util.item_to_place(row.name)
    if not row.item or not S.simple(row.item) then
      return nil, { error = "item", unsupported = row.name }
    end
    need(row.item, row.count)
    if row.supply then
      need(row.supply, row.amount)
    end
  end
  w.index = 1
  local clear = #(w.clear or {})
  o.review = a.action == "schedule" or clear > 0
  if clear > 0 then
    o.description = o.description .. (" Remove %d marked trees or rocks."):format(clear)
  end
  if next(o.need) then
    o.description = o.description .. " Parts: " .. S.list(o.need) .. "."
  end
  if w.home then
    o.center = w.home
  elseif w.at then
    o.center = w.at
  else
    o.center = w.rows[9].position
  end
  local plan = S.plan(p, c, o)
  o.missing = plan.missing
  local result = {
    need = o.need,
    missing = o.missing,
    placements = #w.rows,
    clear = clear,
    review_reasons = a.action == "schedule" and { "schedule" } or clear > 0 and { "clear" } or {},
    side = w.side,
    x = o.center.x,
    y = o.center.y,
    end_x = w.mine and w.mine.x,
    end_y = w.mine and w.mine.y,
  }
  return o, result
end
local function exact(e, p, entry)
  return e.valid
    and e.surface == p.surface
    and e.force.name == "neutral"
    and e.name == entry.name
    and e.position.x == entry.position.x
    and e.position.y == entry.position.y
    and e.minable
end
function C.current(p, o)
  local w = o.works
  if o.action == "schedule" then
    return T.unchanged(p, w, zones(p))
  end
  for _, entry in ipairs(w.clear) do
    if not exact(entry.entity, p, entry) then
      return false
    end
  end
  return true
end
local function walk(pos, radius)
  A.enqueue("main", { kind = "goto", mate = true, journey = true, position = pos, radius = radius })
end
local function supply(inv, into, row)
  if not into then
    return false
  end
  local stack = { name = row.supply, quality = "normal", count = row.amount }
  local n = inv.remove(stack)
  if n == 0 then
    return false
  end
  stack.count = n
  local used = into.insert(stack)
  if used < n then
    stack.count = n - used
    inv.insert(stack)
  end
  return used == row.amount
end
local function place(p, c, w, row)
  local inv = c.get_main_inventory()
  if not can_place(p, row) then
    return false
  end
  if row.name == "electric-mining-drill" and not T.deposit(p, row, w.item) then
    return false
  end
  if row.item == "rail" then
    for _, e in pairs(p.surface.find_entities_filtered({ position = row.position, radius = 5, type = rail_types })) do
      if not w.rails[e.unit_number] then
        return false
      end
    end
  end
  local stack = { name = row.item, quality = "normal", count = row.count }
  local part = train[row.name] and inv.find_item_stack({ name = row.item, quality = "normal" }) or nil
  if train[row.name] and not part then
    return false
  end
  if not part then
    local taken = inv.remove(stack)
    if taken < row.count then
      stack.count = taken
      if taken > 0 then
        inv.insert(stack)
      end
      return false
    end
  end
  local ok, e = pcall(function()
    return p.surface.create_entity({
      name = row.name,
      force = p.force,
      position = row.position,
      direction = row.direction,
      item = part,
      create_build_effect_smoke = false,
      move_stuck_players = false,
      preserve_ghosts_and_corpses = true,
      raise_built = true,
    })
  end)
  if not ok or not e then
    if not part then
      inv.insert(stack)
    end
    return false
  end
  if part and part.valid_for_read then
    part.count = part.count - 1
  end
  if not e.valid or util.dist(e.position, row.position) > 0.2 then
    return false
  end
  row.entity = e
  Builder.register_ai_built(e)
  F.changed(e)
  if row.item == "rail" then
    w.rails[e.unit_number] = true
  end
  if row.stop then
    if not e.connected_rail or not w.rails[e.connected_rail.unit_number] then
      return false
    end
    e.backer_name = w[row.stop .. "_name"]
    w[row.stop] = e
  elseif row.name == "rail-signal" then
    if #e.get_connected_rails() == 0 then
      return false
    end
  elseif row.output then
    storage.companion_outputs = storage.companion_outputs or {}
    storage.companion_outputs[e.unit_number] = e
  elseif row.name == "locomotive" then
    w.train = e.train
  end
  if row.supply then
    local into = row.name == "gun-turret" and e.get_inventory(defines.inventory.turret_ammo)
      or e.get_fuel_inventory()
    if not supply(inv, into, row) then
      return false
    end
  end
  return true
end
function C.step(p, c, o, say)
  local w = o.works
  if not w.started then
    w.started, w.rails, o.supply_trip = true, {}, true
  end
  if w.dispatched then
    return T.verify(w)
  end
  if o.action == "schedule" then
    o.stage = "scheduling"
    if not C.current(p, o) then
      return "Train settings or stations changed. Request a new review."
    end
    if util.dist(c.position, w.at) > 6 then
      walk(w.at, 4)
      return
    end
    return T.launch(p, w)
  end
  local row = w.rows[w.index]
  if not row then
    if o.action == "fortify" then
      return "Built the " .. w.side .. " defense. Loaded 10 magazines per turret."
    end
    if o.action == "rail" then
      return "Built the two-way track, two stations and paired signals."
    end
    local report = T.launch(p, w)
    if report then
      return report
    end
    o.stage = "shipping"
    say("Shuttle dispatched. Checking the first load and delivery.")
    return
  end
  o.stage = "constructing"
  local q = row.position
  local excluded = zones(p)
  if protected(p, row, excluded) then
    return "The reserved area changed. I stopped before building there."
  end
  if w.phase ~= row.phase then
    w.phase = row.phase
    say(("%s at (%g, %g)."):format(w.phase, q.x, q.y))
  end
  if util.dist(c.position, q) > 6 then
    walk(q, 4)
    return
  end
  for _, entry in ipairs(row.clear or {}) do
    if not entry.mined then
      local e = entry.entity
      if not exact(e, p, entry) or F.protected(e, excluded) then
        return "The reviewed obstacle changed. Please ask again."
      end
      if not entry.until_tick then
        entry.until_tick = game.tick
          + math.ceil(60 * (e.prototype.mineable_properties.mining_time or 1) / (c.prototype.mining_speed or 0.5))
      end
      if game.tick >= entry.until_tick then
        if not c.mine_entity(e, false) or e.valid then
          return "Couldn't mine the approved obstacle. Check the backpack."
        end
        entry.mined = true
      end
      return
    end
  end
  -- Step off the footprint if the engineer is in the way.
  if not can_place(p, row) and util.dist(c.position, q) < row.half + 1.5 and not row.moved then
    row.moved = true
    for _, v in ipairs({ { 4, 0 }, { -4, 0 }, { 0, 4 }, { 0, -4 } }) do
      local pos = { x = q.x + v[1], y = q.y + v[2] }
      if p.surface.can_place_entity({ name = c.name, position = pos, force = p.force }) then
        walk(pos, 0.8)
        return
      end
    end
  end
  if not place(p, c, w, row) then
    return ("Stopped at %s (%g, %g) after %d placements. Check clearance, connections and supplies."):format(
      row.name,
      q.x,
      q.y,
      w.index - 1
    )
  end
  w.index = w.index + 1
end
C.place = place
return C
