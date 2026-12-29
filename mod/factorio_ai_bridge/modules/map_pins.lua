-- Only remove the exact tag created for this player. Once the player edits
-- or moves a marker, ownership passes to them, even if they reuse our label.
local M = {}
local function state(p)
  storage.companion_pins = storage.companion_pins or {}
  local st = storage.companion_pins[p.index]
  if not st then
    st = { serial = 0, rows = {} }
    storage.companion_pins[p.index] = st
  end
  return st
end
local function owned(v)
  local tag = v.tag
  if
    not tag
    or not tag.valid
    or tag.last_user
    or tag.text ~= v.text
    or tag.force ~= v.force
    or tag.surface ~= v.surface
  then
    return false
  end
  local icon = tag.icon
  return icon
    and icon.type == "virtual"
    and icon.name == "signal-info"
    and tag.position.x == v.x
    and tag.position.y == v.y
    and tag.tag_number == v.number
end
function M.tick()
  for _, st in pairs(storage.companion_pins or {}) do
    for id, v in pairs(st.rows) do
      if not owned(v) then
        st.rows[id] = nil
      elseif v.expires and game.tick >= v.expires then
        v.tag.destroy()
        st.rows[id] = nil
      end
    end
  end
end
local function view(id, v)
  return { id = id, x = v.x, y = v.y, label = v.label, temporary = v.expires ~= nil }
end
function M.list(p, a)
  local offset = a.offset or 0
  if type(offset) ~= "number" or offset < 0 or offset % 1 ~= 0 then
    return { error = "offset" }
  end
  local st = state(p)
  local ids = {}
  for id, v in pairs(st.rows) do
    if not owned(v) then
      st.rows[id] = nil
    elseif v.surface == p.surface and v.force == p.force then
      ids[#ids + 1] = id
    end
  end
  table.sort(ids)
  local result = { total = #ids, rows = {} }
  for i = offset + 1, math.min(#ids, offset + 32) do
    local id = ids[i]
    result.rows[#result.rows + 1] = view(id, st.rows[id])
  end
  if #ids > offset + 32 then
    result.next_offset = offset + 32
  end
  return result
end
local function coord(n)
  return type(n) == "number" and math.abs(n) < 1000000
end
local function place(p, x, y, label, expires)
  if
    not coord(x)
    or not coord(y)
    or type(label) ~= "string"
    or not label:find("%S")
    or #label > 96
    or label:find("[%c%[%]]")
  then
    return { error = "invalid_pin" }
  end
  if not p.force.is_chunk_charted(p.surface, { math.floor(x / 32), math.floor(y / 32) }) then
    return { error = "uncharted" }
  end
  local st = state(p)
  for id, v in pairs(st.rows) do
    if
      v.surface == p.surface
      and v.force == p.force
      and math.abs(v.x - x) < 0.004
      and math.abs(v.y - y) < 0.004
      and v.label == label
      and owned(v)
    then
      if not expires or v.expires then
        v.expires = expires
      end
      return view(id, v)
    end
  end
  local id = st.serial + 1
  local text = ("Engineer #%d · %s"):format(id, label)
  local tag = p.force.add_chart_tag(
    p.surface,
    { position = { x = x, y = y }, text = text, icon = { type = "virtual", name = "signal-info" } }
  )
  if not tag then
    return { error = "pin_unavailable" }
  end
  st.serial = id
  local v = {
    tag = tag,
    number = tag.tag_number,
    text = text,
    label = label,
    x = tag.position.x,
    y = tag.position.y,
    surface = p.surface,
    force = p.force,
    expires = expires,
  }
  st.rows[id] = v
  return view(id, v)
end
function M.temporary(p, q, label)
  return place(p, q.x, q.y, label, game.tick + 18000)
end
function M.change(p, a)
  if a.op == "add" then
    return place(p, a.x, a.y, a.label or "Site")
  end
  if a.op ~= "clear" and (a.op ~= "remove" or type(a.id) ~= "number" or a.id % 1 ~= 0 or a.id < 1) then
    return { error = "invalid_pin" }
  end
  local st = state(p)
  local removed = 0
  for id, v in pairs(st.rows) do
    if not owned(v) then
      st.rows[id] = nil
    elseif (a.op == "clear" or id == a.id) and v.surface == p.surface and v.force == p.force then
      v.tag.destroy()
      st.rows[id] = nil
      removed = removed + 1
    end
  end
  return { removed = removed }
end
return M
