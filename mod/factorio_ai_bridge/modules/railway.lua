-- Single track. A point on a straight is an odd/odd rail centre.
-- Use local forward/right coordinates so station equipment rotates with the route.
local R = {}
local N, E, S, W = 0, 4, 8, 12
local vec = { [N] = { 0, -1 }, [E] = { 1, 0 }, [S] = { 0, 1 }, [W] = { -1, 0 } }
local function at(q, d, f, r)
  local v = vec[d]
  return { x = q.x + v[1] * f - v[2] * r, y = q.y + v[2] * f + v[1] * r }
end
function R.snap(q, d, f, r)
  local p = at(q, d, f, r)
  return { x = math.floor(p.x / 2) * 2 + 1, y = math.floor(p.y / 2) * 2 + 1 }
end
function R.axes(a, b)
  local dx, dy = b.x - a.x, b.y - a.y
  local x, y = dx > 0 and E or W, dy > 0 and S or N
  if math.abs(dx) >= math.abs(dy) then
    return x, y, math.abs(dx), math.abs(dy)
  end
  return y, x, math.abs(dy), math.abs(dx)
end
local function row(name, q, d, phase)
  return { name = name, position = q, direction = d, phase = phase }
end
local function insert(rows, name, q, d, phase)
  local e = row(name, q, d, phase)
  rows[#rows + 1] = e
  return e
end
local function turn(rows, start, d, e)
  -- The 90 degree template from rust/src/geometry/templates/rail.rs in local axes.
  local right = (e - d) % 16 == 4
  local a, b = (d + (right and 2 or 0)) % 16, (e + (right and 8 or 10)) % 16
  local function point(x, y)
    return at(start, d, x, right and y or -y)
  end
  insert(rows, "curved-rail-a", point(3, 0), a, "Lay track")
  insert(rows, "curved-rail-b", point(8, 2), a, "Lay track")
  insert(rows, "curved-rail-b", point(12, 6), b, "Lay track")
  insert(rows, "curved-rail-a", point(14, 11), b, "Lay track")
  return point(14, 14)
end
local function legs(a, b, swap)
  local d, e, x, y = R.axes(a, b)
  if x + y > 4096 then
    return
  end
  if y == 0 and x >= 60 then
    return { { d, x } }
  end
  if y >= 42 then
    if swap then
      d, e, x, y = e, d, y, x
    end
    return { { d, x - 14 }, { e, y - 14 } }
  end
  if y >= 28 and x >= 84 then
    local h = 2 * math.floor((x - 28) / 4)
    return { { d, h }, { e, y - 28 }, { d, x - 28 - h } }
  end
end
local function terminal(rows, anchor, d, mine, w)
  local station =
    insert(rows, "train-stop", at(anchor, d, 0, mine and 2 or -2), mine and d or (d + 8) % 16, "Set up stations")
  station.stop = mine and "load" or "unload"
  if not w.item then
    return
  end
  local wagon = at(anchor, d, mine and -10 or 10, 0)
  local phase = mine and "Connect the mine" or "Build unloading dock"
  insert(rows, "medium-electric-pole", at(wagon, d, 0.5, 2.5), nil, phase)
  for _, i in ipairs({ -1.5, 1.5 }) do
    if mine then
      insert(rows, "electric-mining-drill", at(wagon, d, i, 4.5), (d + 12) % 16, phase)
    end
    local chest = insert(rows, "iron-chest", at(wagon, d, i, 2.5), nil, phase)
    chest.output = not mine
    insert(rows, "inserter", at(wagon, d, i, 1.5), (d + (mine and 4 or 12)) % 16, phase)
  end
end
function R.layout(a, b, item, swap)
  local path = legs(a, b, swap)
  if not path then
    return
  end
  local first, last = path[1][1], path[#path][1]
  local w = { rows = {}, home = a, mine = b, item = item, first = first, last = last }
  local rows, back = w.rows, {}
  local q = a
  local function pair(pos, d)
    -- Both signals share a block boundary. The reverse side must face away.
    local orientation = d % 8
    local center = at(pos, orientation, orientation == N and -0.5 or 0.5, 0)
    insert(back, "rail-signal", at(center, orientation, 0, 1.5), orientation + 8, "Signal both ways")
    insert(back, "rail-signal", at(center, orientation, 0, -1.5), orientation, "Signal both ways")
  end
  for i, leg in ipairs(path) do
    local d, n = leg[1], leg[2]
    if i > 1 then
      q = turn(rows, q, path[i - 1][1], d)
    end
    local lo, hi = i == 1 and -4 or 0, n + (i == #path and 4 or 0)
    local left, right = i == 1 and 6 or 0, n - (i == #path and 6 or 0)
    local next_signal = i == 1 and 24 or 6
    local pole = left
    for x = lo, hi, 2 do
      local pos = at(q, d, x, 0)
      insert(rows, "straight-rail", pos, d % 8, "Lay track")
      if x >= next_signal and x <= n - (i == #path and 24 or 4) then
        pair(pos, d)
        next_signal = x + 64
      end
      if item and x == pole then
        insert(
          back,
          "big-electric-pole",
          at(pos, d, 0, (i == 1 and x == left or i == #path and x == right) and 3 or 4),
          nil,
          "Connect power"
        )
        pole = (right - x <= 26) and right or x + 20
      end
    end
    q = at(q, d, n, 0)
  end
  terminal(rows, b, last, true, w)
  for i = #back, 1, -1 do
    rows[#rows + 1] = back[i]
  end
  terminal(rows, a, first, false, w)
  if item then
    for _, i in ipairs({ 3, 10, 17 }) do
      local stock = insert(
        rows,
        i == 10 and "cargo-wagon" or "locomotive",
        at(a, first, i, 0),
        i == 3 and (first + 8) % 16 or first,
        "Assemble train"
      )
      if i ~= 10 then
        stock.supply, stock.amount = "coal", 50
      end
    end
  end
  return w
end
return R
