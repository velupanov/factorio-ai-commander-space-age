-- The map reflects the live movement controller. Never request paths, reveal
-- chunks, change player tags or turn a planned destination into a fake route.
local Progress = require("modules.work_progress")
local util = require("modules.util")
local M = {}
local foot, train = { 0.14, 0.89, 1 }, { 1, 0.55, 0.12 }
local dark, gold = { 0.035, 0.065, 0.09, 0.90 }, { 1, 0.87, 0.28 }

local function trim(pool, keep)
  for i = #pool, keep + 1, -1 do
    for _, obj in ipairs(pool[i]) do
      if obj.valid then
        obj.destroy()
      end
    end
    pool[i] = nil
  end
end

function M.clear()
  local s = storage.companion_route_map
  if s then
    trim(s.edges, 0)
    trim(s.arrows, 0)
    trim(s.marks, 0)
    storage.companion_route_map = nil
  end
end

local function draw(s, fn, args)
  args.surface, args.forces, args.render_mode = s.surface, { s.force }, "chart"
  return fn(args)
end

-- Keep only bends and the final point. The original waypoint index lets the
-- tail advance without scanning a long path every time the character moves.
local function add(points, p, i)
  local n = #points
  local a, b = points[n - 1], points[n]
  if b and p.x == b.x and p.y == b.y then
    b.i = i
    return
  end
  if a then
    local x, y, u, v = b.x - a.x, b.y - a.y, p.x - b.x, p.y - b.y
    if math.abs(x * v - y * u) < 0.000001 and x * u + y * v > 0 then
      n = n - 1
    end
  end
  points[n + 1] = { x = p.x, y = p.y, i = i }
end

local function walking(s, a)
  if s.source ~= a.path then
    s.source, s.bends, s.first = a.path, {}, 1
    for i, p in ipairs(a.path or {}) do
      add(s.bends, p, i)
    end
  end
  local points = {}
  if not a.path then
    return points
  end
  local i = a.path_i or 1
  if not a.path[i] then
    return points
  end
  while s.bends[s.first] and s.bends[s.first].i < i do
    s.first = s.first + 1
  end
  add(points, a.entity.position)
  add(points, a.path[i])
  for j = s.first, #s.bends do
    add(points, s.bends[j])
  end
  return points
end

-- The passenger may be waiting in a stationary train, or the schedule may
-- have changed. Only show rails from a live path to the intended stop.
local function riding(r)
  local v = r.vehicle
  local t = v.valid and v.train
  local path = t and t.valid and t.path_end_stop == r.to and t.path
  local points = {}
  if path and path.valid then
    add(points, v.position)
    local rails = path.rails
    for i = math.max(1, path.current), path.size do
      local rail = rails[i]
      if not rail or not rail.valid then
        break
      end
      add(points, rail.position)
    end
  end
  return points
end

-- A single long straight can cross fog even when both endpoints are known.
-- Split exactly at chunk boundaries and coalesce the charted runs.
local function clip(p, q, charted, emit)
  local dx, dy = q.x - p.x, q.y - p.y
  local times = {}
  local function crossings(a, b)
    for k = math.floor(math.min(a, b) / 32) + 1, math.floor(math.max(a, b) / 32) do
      local t = (32 * k - a) / (b - a)
      if t > 0 and t < 1 then
        times[#times + 1] = t
      end
    end
  end
  crossings(p.x, q.x)
  crossings(p.y, q.y)
  if #times == 0 then
    if charted((p.x + q.x) / 2, (p.y + q.y) / 2) then
      emit(p, q)
    end
    return
  end
  table.sort(times)
  times[#times + 1] = 1
  local prev, start = 0, nil
  local function at(t)
    return { x = p.x + t * dx, y = p.y + t * dy }
  end
  for _, t in ipairs(times) do
    if t > prev then
      local mid = (prev + t) / 2
      if charted(p.x + mid * dx, p.y + mid * dy) then
        start = start or at(prev)
      elseif start then
        emit(start, at(prev))
        start = nil
      end
      prev = t
    end
  end
  if start then
    emit(start, q)
  end
end

local function stroke(s, i, p, q)
  local pair = s.edges[i] or {}
  s.edges[i] = pair
  -- Usually only the first segment moves. Leave the rest in the renderer.
  local head = pair.x1 ~= p.x or pair.y1 ~= p.y
  local tail = pair.x2 ~= q.x or pair.y2 ~= q.y
  pair.x1, pair.y1, pair.x2, pair.y2 = p.x, p.y, q.x, q.y
  for k = 1, 2 do
    local line = pair[k]
    if line and line.valid then
      if head then
        line.from = p
      end
      if tail then
        line.to = q
      end
    else
      pair[k] = draw(
        s,
        rendering.draw_line,
        { from = p, to = q, color = k == 1 and dark or s.color, width = k == 1 and 10 or 5 }
      )
    end
  end
end

local function arrow(s, i, p, q, along, length)
  local dx, dy = (q.x - p.x) / length, (q.y - p.y) / length
  local x, y = q.x - along * dx, q.y - along * dy
  local vertices = { { x + dx, y + dy }, { x - dx + dy, y - dy - dx }, { x - dx - dy, y - dy + dx } }
  local old = s.arrows[i] and s.arrows[i][1]
  if old and old.valid then
    old.vertices = vertices
  else
    s.arrows[i] = { draw(s, rendering.draw_polygon, { vertices = vertices, color = s.color }) }
  end
end

local function trace(s, points, charted)
  local n, arrows, segments, total = 0, 0, {}, 0
  local function visible(p, q)
    local length = util.dist(p, q)
    if length < 0.01 then
      return
    end
    n = n + 1
    stroke(s, n, p, q)
    total = total + length
    segments[n] = { p = p, q = q, length = length }
  end
  for i = 2, #points do
    clip(points[i - 1], points[i], charted, visible)
  end
  -- Space arrows from the destination so they stay fixed as the route shrinks.
  local spacing = math.max(28, total / 20)
  local offset = math.min(spacing / 2, total / 2)
  for i = n, 1, -1 do
    local v = segments[i]
    while offset < v.length do
      if offset >= 1.2 and offset <= v.length - 1.2 then
        arrows = arrows + 1
        arrow(s, arrows, v.p, v.q, offset, v.length)
      end
      offset = offset + spacing
    end
    offset = offset - v.length
  end
  trim(s.edges, n)
  trim(s.arrows, arrows)
end

local function mark(s, i, p, text)
  local row = s.marks[i] or {}
  s.marks[i] = row
  local function circle(k, radius, color)
    if row[k] and row[k].valid then
      row[k].target = p
    else
      row[k] = draw(s, rendering.draw_circle, { target = p, radius = radius, filled = true, color = color })
    end
  end
  circle(1, 1, dark)
  circle(2, 0.68, gold)
  local label = { x = p.x, y = p.y - 1.25 }
  if row[3] and row[3].valid then
    row[3].target = label
    if row[3].text ~= text then
      row[3].text = text
    end
  else
    row[3] = draw(s, rendering.draw_text, {
      target = label,
      text = text,
      color = gold,
      scale_with_zoom = true,
      scale = 1.1,
      use_rich_text = false,
      alignment = "center",
      vertical_alignment = "bottom",
    })
  end
end

function M.tick(a)
  local c = a and a.companion and a.entity
  local t = a and a.task
  local ride = a and a.ride
  if not (c and c.valid and t) or (ride and (ride.cancel or not ride.to.valid)) then
    return M.clear()
  end
  local goal, via, what
  if ride then
    goal, via, what = t.rail_goal or ride.to.position, ride.to.position, "Leave train"
  elseif t.rail and t.rail.from.valid and t.rail.to.valid and t.rail_goal then
    goal, via, what = t.rail_goal, a.goal or t.rail.from.position, "Board train"
  elseif t.walking and a.goal then
    goal = a.goal
    local leg = a.route and a.route.leg
    if leg and leg.target and leg.target.valid then
      via, what = leg.target.position, leg.target.type == "tree" and "Cut tree" or "Mine rock"
    elseif leg and not leg.target then
      via, what = leg.point, "Detour"
    end
  end
  if not goal then
    return M.clear()
  end
  local color = ride and train or foot
  local s = storage.companion_route_map
  if not s or s.surface ~= c.surface or s.force ~= c.force or s.by_train ~= (ride ~= nil) then
    M.clear()
    s = {
      surface = c.surface,
      force = c.force,
      by_train = ride ~= nil,
      color = color,
      edges = {},
      arrows = {},
      marks = {},
    }
    storage.companion_route_map = s
  end
  local chunks = {}
  local function charted(x, y)
    local i, j = math.floor(x / 32), math.floor(y / 32)
    chunks[i] = chunks[i] or {}
    if chunks[i][j] == nil then
      chunks[i][j] = c.force.is_chunk_charted(c.surface, { i, j })
    end
    return chunks[i][j]
  end
  trace(s, ride and riding(ride) or walking(s, a), charted)
  local order = storage.companion_work and storage.companion_work.order
  local label = Progress.destination(a, order)
  local marks = 0
  local show_goal = charted(goal.x, goal.y)
  if via and charted(via.x, via.y) then
    if show_goal and util.dist(via, goal) < 12 then
      label = what .. "  ›  " .. label
    else
      marks = marks + 1
      mark(s, marks, via, what)
    end
  end
  if show_goal then
    marks = marks + 1
    mark(s, marks, goal, label)
  end
  trim(s.marks, marks)
end
return M
