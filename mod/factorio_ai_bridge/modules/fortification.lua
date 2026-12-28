-- Observe only live threats. Select the most exposed side of the local factory.
local D = {}
local dirs = { north = { 0, -1 }, east = { 1, 0 }, south = { 0, 1 }, west = { -1, 0 } }
local sides = { "north", "east", "south", "west" }
local function sector(dx, dy)
  if math.abs(dx) > math.abs(dy) then
    return dx > 0 and "east" or "west"
  end
  return dy > 0 and "south" or "north"
end
local function projected(dx, dy, v)
  return v[1] * dx + v[2] * dy, v[1] * dy - v[2] * dx
end
function D.scan(p, a)
  local center = a.x and { x = a.x, y = a.y } or p.position
  local report = {
    x = center.x,
    y = center.y,
    spitters = 0,
    biters = 0,
    worms = 0,
    nests = 0,
    walls = 0,
    turrets = 0,
    empty = 0,
    damaged = 0,
  }
  local score, edges = {}, {}
  for _, side in ipairs(sides) do
    score[side], edges[side] = 0, 6
  end
  for _, e in
    pairs(p.surface.find_entities_filtered({
      position = center,
      radius = 128,
      force = "enemy",
      type = { "unit", "turret", "unit-spawner" },
    }))
  do
    local q = e.position
    if p.force.is_chunk_visible(p.surface, { math.floor(q.x / 32), math.floor(q.y / 32) }) then
      local dx, dy = q.x - center.x, q.y - center.y
      local key = e.type == "turret" and "worms"
        or e.type == "unit-spawner" and "nests"
        or e.name:find("spitter", 1, true) and "spitters"
        or "biters"
      report[key] = report[key] + 1
      local side, distance = sector(dx, dy), math.sqrt(dx * dx + dy * dy)
      score[side] = score[side] + (key == "spitters" and 36 or 20) / (1 + distance / 32)
      report.closest = math.min(report.closest or 128, math.floor(distance))
    end
  end
  local buildings = {
    "wall",
    "gate",
    "ammo-turret",
    "electric-turret",
    "fluid-turret",
    "assembling-machine",
    "furnace",
    "mining-drill",
    "boiler",
    "lab",
    "generator",
    "rocket-silo",
    "roboport",
  }
  for _, e in
    pairs(p.surface.find_entities_filtered({ position = center, radius = 48, force = p.force, type = buildings }))
  do
    local dx, dy = e.position.x - center.x, e.position.y - center.y
    local side = sector(dx, dy)
    local range, offset = projected(dx, dy, dirs[side])
    if e.health and e.health < e.max_health then
      report.damaged = report.damaged + 1
      score[side] = score[side] + 3
    end
    if e.type == "wall" or e.type == "gate" then
      report.walls = report.walls + 1
      score[side] = score[side] - 0.18
    elseif e.type:find("turret", 1, true) then
      report.turrets = report.turrets + 1
      if e.type == "ammo-turret" and e.get_inventory(defines.inventory.turret_ammo).is_empty() then
        report.empty = report.empty + 1
        score[side] = score[side] + 1
      elseif e.type ~= "electric-turret" or e.energy > 0 then
        score[side] = score[side] - 3
      end
    elseif math.abs(offset) < 12 then
      edges[side] = math.max(edges[side], math.ceil(range) + 2)
    end
  end
  local best = "north"
  for _, side in ipairs(sides) do
    if score[side] > score[best] then
      best = side
    end
  end
  report.side = a.side or best
  if not dirs[report.side] then
    return { error = "item" }
  end
  report.edge = edges[report.side]
  return report
end
local function segment(center, v, distance, shift, ammo)
  local rows = {}
  local function add(name, forward, lateral)
    local dx, dy = v[1], v[2]
    local x = center.x + dx * (distance + forward) - dy * (lateral + shift)
    local y = center.y + dy * (distance + forward) + dx * (lateral + shift)
    rows[#rows + 1] = { name = name, position = { x = x, y = y }, phase = "Build perimeter" }
  end
  for i = -8, 7 do
    add("stone-wall", 0.5, i + 0.5)
  end
  for _, i in ipairs({ -4, 4 }) do
    add("gun-turret", -4, i)
    rows[#rows].supply = ammo
    rows[#rows].amount = 10
  end
  return rows
end
function D.plan(p, a, test)
  local r = D.scan(p, a)
  if r.error then
    return nil, r.error
  end
  local pos = { x = math.floor(r.x), y = math.floor(r.y) }
  local ammo = a.ammo or "firearm-magazine"
  if ammo ~= "firearm-magazine" and ammo ~= "piercing-rounds-magazine" and ammo ~= "uranium-rounds-magazine" then
    return nil, "item"
  end
  for _, extra in ipairs({ 0, 2, 4, 6, 8, 10, 12, 16, 20, 24 }) do
    for _, shift in ipairs({ 0, 4, -4, 8, -8, 12, -12, 16, -16 }) do
      local rows = segment(pos, dirs[r.side], r.edge + 6 + extra, shift, ammo)
      local plan = { rows = rows, side = r.side, ammo = ammo }
      if test(plan, false) then
        local q = rows[9].position
        plan.description = ("Defend the %s side at (%g, %g) with 16 walls, two gun turrets and 10 %s in each."):format(
          r.side,
          q.x,
          q.y,
          ammo
        )
        return plan
      end
    end
  end
  return nil, "conflict"
end

-- A normal blueprint never forces deconstruction or replaces a user's cursor.
function D.stamp(p, w, op)
  local temp = game.create_inventory(1)
  local ok, result = pcall(function()
    local bp = temp[1]
    assert(bp.set_stack({ name = "blueprint" }))
    local entities = {}
    local l, r, t, b = math.huge, -math.huge, math.huge, -math.huge
    for i, row in ipairs(w.rows) do
      local pos, d = row.position, row.name == "stone-wall" and 0.5 or 1
      l, r = math.min(l, pos.x - d), math.max(r, pos.x + d)
      t, b = math.min(t, pos.y - d), math.max(b, pos.y + d)
      entities[i] = { entity_number = i, name = row.name, position = { x = pos.x, y = pos.y } }
    end
    local center = { x = math.floor((l + r) / 2), y = math.floor((t + b) / 2) }
    for _, e in ipairs(entities) do
      e.position.x = e.position.x - center.x
      e.position.y = e.position.y - center.y
    end
    bp.set_blueprint_entities(entities)
    bp.label = "Engineer - " .. w.side .. " defense"
    local result = { side = w.side, x = center.x, y = center.y, started = true }
    if op == "mark" then
      local ghosts = bp.build_blueprint({
        surface = p.surface,
        force = p.force,
        position = center,
        build_mode = defines.build_mode.normal,
        raise_built = true,
      })
      if not ghosts or #ghosts == 0 then
        return { error = "conflict" }
      end
      result.marked = #ghosts
    end
    if p.cursor_stack and not p.cursor_stack.valid_for_read then
      result.copied = p.cursor_stack.transfer_stack(bp)
    end
    if not result.copied and not result.marked then
      return { error = "cursor_busy" }
    end
    return result
  end)
  temp.destroy()
  if not ok then
    log("[Engineer] Defense blueprint: " .. tostring(result))
    return { error = "conflict" }
  end
  return result
end
return D
