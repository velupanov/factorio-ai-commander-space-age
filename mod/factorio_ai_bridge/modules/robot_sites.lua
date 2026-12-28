-- Service layouts are generated locally. A model can request quantities, never entities.
local F = require("modules.factory_state")
local util = require("modules.util")
local S = require("modules.materials")
local Scanner = require("modules.scanner")
local R = {}
function R.zones(p)
  return Scanner.read_map_tags({ surface = p.surface.name }).no_ai
end
function R.allowed(p, e, z)
  return e
    and e.valid
    and e.surface == p.surface
    and e.force == p.force
    and not e.to_be_deconstructed()
    and not e.to_be_upgraded()
    and not F.protected(e, z)
end
function R.box(row)
  local q, proto = row.position, prototypes.entity[row.name]
  local dx, dy = proto.tile_width / 2, proto.tile_height / 2
  return {
    math.floor(q.x - dx + 0.01),
    math.floor(q.y - dy + 0.01),
    math.ceil(q.x + dx - 0.01),
    math.ceil(q.y + dy - 0.01),
  }
end
function R.free(p, row, z)
  local q = row.position
  local b = R.box(row)
  if
    b[3] - b[1] ~= prototypes.entity[row.name].tile_width
    or b[4] - b[2] ~= prototypes.entity[row.name].tile_height
  then
    return false
  end
  for i = math.floor(b[1] / 32), math.floor((b[3] - 1) / 32) do
    for j = math.floor(b[2] / 32), math.floor((b[4] - 1) / 32) do
      if not p.force.is_chunk_charted(p.surface, { i, j }) then
        return false
      end
    end
  end
  for _, v in pairs(z) do
    local a = v.box
    if b[1] < a[3] and b[3] > a[1] and b[2] < a[4] and b[4] > a[2] then
      return false
    end
  end
  if
    p.surface.count_entities_filtered({
      area = { { b[1] + 0.01, b[2] + 0.01 }, { b[3] - 0.01, b[4] - 0.01 } },
      type = { "entity-ghost", "tile-ghost", "character-corpse", "item-request-proxy" },
      limit = 1,
    }) > 0
  then
    return false
  end
  return p.surface.can_place_entity({
    name = row.name,
    position = q,
    force = p.force,
    direction = row.direction,
    build_check_type = defines.build_check_type.manual,
  })
end
function R.row(name, x, y, d)
  return { name = name, position = { x = x, y = y }, direction = d or 0 }
end
function R.reserve(p, w, rows)
  local used = {}
  for _, row in ipairs(rows) do
    if not R.free(p, row, w.zones) then
      return false
    end
    local b = R.box(row)
    for x = b[1], b[3] - 1 do
      for y = b[2], b[4] - 1 do
        local k = x .. ":" .. y
        if w.reserved[k] or used[k] then
          return false
        end
        used[k] = true
      end
    end
  end
  for k in pairs(used) do
    w.reserved[k] = true
  end
  for _, r in ipairs(rows) do
    w.services[#w.services + 1] = r
  end
  return true
end
local function near(p, w, q, maker, limit)
  local x, y = math.floor(q.x), math.floor(q.y)
  for rad = 0, limit do
    for t = -rad, rad do
      for _, delta in ipairs({ { t, rad }, { rad, t }, { t, -rad }, { -rad, t } }) do
        local rows = maker(x + delta[1], y + delta[2])
        if R.reserve(p, w, rows) then
          return rows
        end
      end
    end
  end
end
function R.port(p, w, q, limit)
  local rows = near(p, w, q, function(x, y)
    return { R.row("roboport", x, y) }
  end, limit or 12)
  return rows and rows[1]
end
function R.depot(p, w, q, stock)
  local rows = near(p, w, q, function(x, y)
    local box = R.row("passive-provider-chest", x + 0.5, y + 0.5)
    box.seed = stock
    return { box }
  end, 9)
  return rows and rows[1]
end
local function ready(p, item)
  local r = p.force.recipes[item]
  return r and r.enabled
end
local function inputs(p, recipe, n)
  local parts = {}
  for _, ing in pairs(p.force.recipes[recipe].ingredients) do
    if ing.type ~= "item" then
      return
    end
    parts[ing.name] = ing.amount * n
  end
  return parts
end
-- Native inserters read total robot signals from the new port. They continue
-- working after the player disconnects. Frame production uses input materials,
-- not the engineer's inventory or a hidden crafting bonus.
function R.factory(p, w, q, a)
  local con, log = a.construction or 25, a.logistic or 50
  if con + log == 0 then
    return "item"
  end
  local assembler = ready(p, "assembling-machine-2") and "assembling-machine-2" or "assembling-machine-1"
  local requests = ready(p, "requester-chest")
  for _, name in pairs({ "roboport", assembler, "inserter", "flying-robot-frame" }) do
    if not ready(p, name) then
      return "locked"
    end
  end
  if (con > 0 and not ready(p, "construction-robot")) or (log > 0 and not ready(p, "logistic-robot")) then
    return "locked"
  end
  local function line(x, y)
    local port = R.row("roboport", x, y)
    local rows = { port }
    local function add(name, u, v, d)
      local r = R.row(name, x + u, y + v, d)
      rows[#rows + 1] = r
      return r
    end
    local function make_arm(side, recipe, signal, target)
      if target == 0 then
        return
      end
      local m = add(assembler, side * 2.5, 4.5)
      m.recipe = recipe
      local box = add(requests and "requester-chest" or "iron-chest", side * 2.5, 7.5)
      box.inputs = inputs(p, recipe, math.min(10, target))
      if requests then
        box.requests = box.inputs
      end
      -- Bootstrap production before a first logistics robot is available.
      if recipe == "logistic-robot" and w.logistic == 0 or not requests or w.logistic == 0 and log == 0 then
        box.seed = inputs(p, recipe, 1)
      end
      local input = add("inserter", side * 2.5, 6.5, 8)
      if not requests then
        box.feed = { machine = m, input = input, parts = inputs(p, recipe, 1) }
      end
      local arm = add("inserter", side * 1.5, 2.5, 8)
      arm.gate = { port = port, signal = signal, count = target }
    end
    make_arm(-1, "logistic-robot", "signal-Y", log)
    make_arm(1, "construction-robot", "signal-T", con)
    if requests then
      local m = add(assembler, 0.5, -5.5)
      m.recipe = "flying-robot-frame"
      local chest = add("requester-chest", 0.5, -8.5)
      chest.requests = inputs(p, m.recipe, 5)
      chest.inputs = chest.requests
      add("inserter", 0.5, -7.5, 0)
      local out = add("passive-provider-chest", 0.5, -2.5)
      out.bar = 1
      add("inserter", 0.5, -3.5, 0)
    end
    return rows
  end
  local rows = near(p, w, q, line, 24)
  if not rows then
    return "conflict"
  end
  w.factory = { port = rows[1], construction = con, logistic = log, requests = requests }
end
function R.can_tune(p, t, z)
  local signals = {}
  if not R.allowed(p, t.entity, z) then
    return false
  end
  for _, arm in ipairs(t.arms) do
    local e = arm.entity
    if not R.allowed(p, e, z) or e.drop_target ~= t.entity or util.dist(e.position, arm.pos) > 0.01 then
      return false
    end
    local cb = e.get_control_behavior()
    local cc = cb and cb.circuit_condition
    local cond = cc and (cc.condition or cc)
    if
      not cond
      or not cb.circuit_enable_disable
      or cond.comparator ~= "<"
      or not cond.first_signal
      or cond.first_signal.name ~= arm.signal
      or cond.constant ~= arm.count
    then
      return false
    end
    signals[arm.signal] = true
  end
  return (t.logistic == 0 or signals["signal-Y"]) and (t.construction == 0 or signals["signal-T"])
end
function R.remember(port, arms, con, log, feeds)
  local records = storage.companion_robot_factories or {}
  for key, f in pairs(records) do
    if not f.entity.valid then
      records[key] = nil
    end
  end
  local key = port.unit_number
  local prev = records[key]
  feeds = feeds or (prev and prev.feeds)
  records[key] = { entity = port, arms = arms, construction = con, logistic = log, feeds = feeds }
  local s = storage.companion_work
  if s and feeds and next(feeds) then
    s.refill = s.refill or {}
    s.refill[key] = true
  end
  storage.companion_robot_factories = records
end
function R.perimeter(p, w, targets, ammo)
  if ammo ~= "firearm-magazine" and ammo ~= "piercing-rounds-magazine" and ammo ~= "uranium-rounds-magazine" then
    return "item"
  end
  if not ready(p, "requester-chest") or not ready(p, "repair-pack") then
    return "locked"
  end
  w.guns, w.skipped = {}, 0
  for _, e in ipairs(targets) do
    local linked = false
    local q = e.position
    for _, arm in
      pairs(p.surface.find_entities_filtered({ type = "inserter", position = q, radius = 4, force = p.force }))
    do
      if arm.drop_target == e then
        linked = true
        break
      end
    end
    if not linked and #w.guns < 64 and R.allowed(p, e, w.zones) then
      for _, d in ipairs({ { 0, 1, 8 }, { 1, 0, 4 }, { 0, -1, 0 }, { -1, 0, 12 } }) do
        for _, side in ipairs({ -0.5, 0.5 }) do
          local function point(n)
            return q.x + d[1] * n + d[2] * side, q.y + d[2] * n + d[1] * side
          end
          local box = R.row("requester-chest", point(2.5))
          local x, y = point(1.5)
          local arm = R.row("inserter", x, y, d[3])
          box.requests = { [ammo] = 10 }
          arm.gun = e
          if R.reserve(p, w, { box, arm }) then
            w.guns[#w.guns + 1] = arm
            linked = true
            break
          end
        end
        if linked then
          break
        end
      end
    end
    if not linked then
      w.skipped = w.skipped + 1
    end
  end
  w.ammo = ammo
end
function R.filters(e)
  local sections = e.get_logistic_sections()
  if not sections then
    return
  end
  local out = {}
  for _, sec in pairs(sections.sections) do
    out[#out + 1] = {
      active = sec.active,
      manual = sec.is_manual,
      group = sec.group,
      multiplier = sec.multiplier,
      filters = sec.filters,
    }
  end
  return helpers.table_to_json(out)
end
function R.configure(p, w, q, a)
  if not S.carry(a.item) or not a.count or a.count < 1 then
    return "item"
  end
  local found =
    p.surface.find_entities_filtered({ position = q, radius = 0.75, force = p.force, name = "requester-chest" })
  if #found == 1 then
    local e = found[1]
    if not R.allowed(p, e, w.zones) or e.quality.name ~= "normal" then
      return "conflict"
    end
    local current = R.filters(e)
    if not current then
      return "conflict"
    end
    local section, index
    for _, sec in pairs(e.get_logistic_sections().sections) do
      for i, f in pairs(sec.filters) do
        if f.value and f.value.name == a.item then
          if
            section
            or not sec.is_manual
            or sec.group ~= ""
            or not sec.active
            or sec.multiplier ~= 1
            or f.max
            or (f.value.quality or "normal") ~= "normal"
          then
            return "robot_filter"
          end
          section, index = sec.index, f.index or i
        end
      end
    end
    w.edit = {
      entity = e,
      pos = e.position,
      original = current,
      section = section,
      index = index,
      item = a.item,
      count = a.count,
    }
  else
    local box = R.row("requester-chest", math.floor(q.x) + 0.5, math.floor(q.y) + 0.5)
    box.requests = { [a.item] = a.count }
    if not R.reserve(p, w, { box }) then
      return "conflict"
    end
  end
end
return R
