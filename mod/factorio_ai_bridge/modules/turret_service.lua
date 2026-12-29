-- Follow-up work for guns built by hand, shared ghost jobs and existing guns
-- explicitly selected by the player. Additions use the ordinary supply queue.
local Pins = require("modules.map_pins")
local R = require("modules.turret_routes")
local L = require("modules.robot_sites")
local T = {}
local names = { "laser-turret", "flamethrower-turret" }
local function nearby(p, a)
  local at = a.x and { x = a.x, y = a.y } or p.position
  local radius = a.radius or 48
  if type(radius) ~= "number" or radius < 1 or radius > 256 then
    return {}
  end
  local z, list = L.zones(p), {}
  for _, e in
    pairs(p.surface.find_entities_filtered({ position = at, radius = radius, name = names, force = p.force }))
  do
    if (not a.id or e.unit_number == a.id) and (not a.name or e.name == a.name) and R.allowed(p, e, z) then
      list[#list + 1] = e
    end
  end
  table.sort(list, function(x, y)
    return x.unit_number < y.unit_number
  end)
  return list
end
function T.scan(p, a)
  local devices = nearby(p, a)
  local r = { total = #devices, ready = 0, rows = {} }
  local offset = a.offset or 0
  for i, e in ipairs(devices) do
    local status = R.read(e)
    if status.ready then
      r.ready = r.ready + 1
    end
    if i > offset and #r.rows < 32 then
      r.rows[#r.rows + 1] = status
    end
  end
  if offset + 32 < #devices then
    r.next_offset = offset + 32
  end
  return r
end
function T.track(q, e)
  if q.connect == false or not e or not e.valid or (e.name ~= names[1] and e.name ~= names[2]) then
    return
  end
  q.service = q.service or { targets = {}, index = 1, verified = 0, failed = 0, after = game.tick + 45 }
  local s = q.service
  s.targets[#s.targets + 1] = { entity = e, pos = e.position, dir = e.direction, name = e.name }
end
function T.submit(p, a, st, project)
  local q = project(p, a.x and { x = a.x, y = a.y } or p.position)
  q.direct, q.connected, q.failures = true, 0, 0
  for _, e in ipairs(nearby(p, a)) do
    T.track(q, e)
  end
  if not q.service then
    return { error = "no_turrets" }
  end
  st.queue[#st.queue + 1] = q
  local n = #q.service.targets
  return { started = true, targets = n, queued = #st.queue, service = true },
    ("Checking power and oil supply for %d turret%s."):format(n, n == 1 and "" or "s")
end
local function current(p, t, z)
  local e = t.entity
  return R.allowed(p, e, z) and e.position.x == t.pos.x and e.position.y == t.pos.y and e.direction == t.dir
end
local function resolve(s, ok, say, why)
  local t = s.targets[s.index]
  if ok then
    s.verified = s.verified + 1
  else
    s.failed = s.failed + 1
  end
  if not ok or #s.targets <= 12 then
    say(("%s at (%g, %g). %s"):format(t.name, t.pos.x, t.pos.y, why))
  end
  s.index = s.index + 1
  s.plan, s.detail, s.deadline, s.changed = nil, nil, nil, nil
  s.after = game.tick
end
local function schedule(q, s, plan, say)
  s.plan = plan
  s.first = q.total + 1
  s.next = s.first
  for _, part in ipairs(plan.path) do
    local row = {
      direct = true,
      utility = true,
      id = q.total + 1,
      name = part.name,
      item = part.name,
      count = 1,
      pos = part.position,
      direction = part.direction,
      links = {},
    }
    q.total = q.total + 1
    q.rows[q.total] = row
    q.bill[row.item] = (q.bill[row.item] or 0) + 1
  end
  local supply = plan.fuel or "live power grid"
  s.detail = ("%s at (%g, %g)   /   %d placements"):format(
    supply,
    plan.source.position.x,
    plan.source.position.y,
    #plan.path
  )
  say("Connecting " .. s.detail .. ".")
  plan.path = nil
end
function T.advance(p, c, q, o, say, z)
  local s = q.service
  local t = s.targets[s.index]
  if not t then
    return false
  end
  o.target = nil
  o.stage = "turret_check"
  if not current(p, t, z) then
    resolve(s, false, say, "Target changed. No further work.")
    return true
  end
  if game.tick < s.after then
    return true
  end
  local state = R.read(t.entity)
  if state.ready then
    local report = state.fuel and ("Verified %s supply, %.2f units in turret."):format(state.fuel, state.buffer)
      or ("Verified powered grid and %d J in turret."):format(state.energy)
    resolve(s, true, say, report)
  elseif state.disabled then
    resolve(s, false, say, "Disabled. Existing controls left unchanged.")
  elseif s.changed then
    resolve(s, false, say, "Source, network or route changed. Inspect the remaining connections.")
  elseif s.plan or state.fuel or state.powered then
    s.deadline = s.deadline or (game.tick + 480)
    if game.tick < s.deadline then
      s.detail = state.energy and "Waiting for power" or "Waiting for fuel"
      s.after = game.tick + 30
    else
      resolve(
        s,
        false,
        say,
        state.energy and "Insufficient power at the turret."
          or "No usable oil reaching the turret. Check the existing feed."
      )
    end
  else
    local route = t.name == "laser-turret" and R.power or R.oil
    local plan, reason = route(p, c, t.entity, z)
    Pins.temporary(p, t.pos, t.name)
    if plan then
      Pins.temporary(p, plan.source.position, plan.fuel or "Power grid")
      schedule(q, s, plan, say)
    else
      resolve(s, false, say, reason)
    end
  end
  return true
end
function T.valid(p, q, row, z)
  local s = q.service
  return s
    and not s.changed
    and s.next == row.id
    and current(p, s.targets[s.index], z)
    and R.valid(p, s.plan, row, z)
end
function T.built(q, row, e)
  local s = q.service
  if not e then
    s.changed = true
  elseif s.plan.placed then
    s.plan.placed[e.unit_number] = true
  end
  s.next = row.id + 1
  s.after = game.tick + 45
end
function T.report(q)
  local s = q.service
  return ("Turret checks finished. %d verified, %d unresolved. Built %d parts, skipped %d."):format(
    s.verified,
    s.failed,
    q.built,
    q.skipped
  )
end
return T
