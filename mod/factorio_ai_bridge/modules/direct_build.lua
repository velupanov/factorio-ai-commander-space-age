-- Only typed additions to a new design can enter this path. Never convert an
-- imported blueprint into a lossy copy or alter a building already on the map.
local W = require("modules.circuit_work")
local F = require("modules.factory_state")
local L = require("modules.robot_sites")
local S = require("modules.materials")
local util = require("modules.util")
local D = {}
local rolling = { locomotive = true, ["cargo-wagon"] = true, ["fluid-wagon"] = true, ["artillery-wagon"] = true }
local function site(p, row, z)
  local q, proto = row.pos, prototypes.entity[row.name]
  local dx, dy = proto.tile_width / 2 - 0.01, proto.tile_height / 2 - 0.01
  if row.direction % 8 == 4 then
    dx, dy = dy, dx
  end
  for i = math.floor((q.x - dx) / 32), math.floor((q.x + dx) / 32) do
    for j = math.floor((q.y - dy) / 32), math.floor((q.y + dy) / 32) do
      if not p.force.is_chunk_charted(p.surface, { i, j }) then
        return false, "uncharted"
      end
    end
  end
  for _, v in pairs(z) do
    local b = v.box
    if q.x + dx >= b[1] and q.x - dx < b[3] and q.y + dy >= b[2] and q.y - dy < b[4] then
      return false
    end
  end
  local area = { { q.x - dx, q.y - dy }, { q.x + dx, q.y + dy } }
  for _, e in pairs(p.surface.find_entities_filtered({ area = area })) do
    if
      e.type ~= "resource"
      and e.type ~= "character"
      and e.type ~= "corpse"
      and e.type ~= "particle"
      and e.type ~= "smoke"
      and not (
        rolling[proto.type]
        and e.force == p.force
        and (
          e.type == "straight-rail"
          or e.type == "half-diagonal-rail"
          or e.type == "curved-rail-a"
          or e.type == "curved-rail-b"
        )
      )
    then
      return false
    end
  end
  return true
end
local function params(p, row)
  return { name = row.name, position = row.pos, force = p.force, direction = row.direction, quality = row.quality }
end
function D.submit(p, bp, at, st, project, batch, z, connect)
  local queue, rows, need, group = {}, {}, {}, {}
  local q
  for _, part in ipairs(bp.entities) do
    local item, n = util.item_to_place(part.name)
    local proto = prototypes.entity[part.name]
    if not item or not proto or proto.has_flag("not-blueprintable") then
      return { error = "direct_part", part = part.name }
    end
    local x, y = part.position.x, part.position.y
    for i = 1, at.rotation / 4 do
      x, y = -y, x
    end
    local row = {
      direct = true,
      id = part.entity_number,
      item = item,
      count = n,
      name = part.name,
      pos = { x = at.x + x, y = at.y + y },
      direction = ((part.direction or 0) + at.rotation) % 16,
      recipe = part.recipe,
      quality = part.quality or "normal",
      control = part.control_behavior,
      belt_end = part.type,
      links = {},
    }
    local valid, why = site(p, row, z)
    if not valid or not p.surface.can_place_entity(params(p, row)) then
      return { error = why or "draft_site", part = row.name, x = row.pos.x, y = row.pos.y }
    end
    rows[row.id] = row
    need[item] = (need[item] or 0) + n
    if not q or q.total >= batch then
      q = project(p, { x = at.x, y = at.y })
      q.group = group
      q.connect = connect
      q.direct, q.connected, q.failures = true, 0, 0
      queue[#queue + 1] = q
    end
    q.rows[#q.rows + 1] = row
    q.total = q.total + 1
    q.bill[item] = (q.bill[item] or 0) + n
  end
  -- Keep only new endpoints. A player replacement at the same coordinates
  -- is never eligible for an unreviewed circuit change.
  for _, w in ipairs(bp.wires or {}) do
    local a, b = rows[w[1]], rows[w[3]]
    -- Keep links shallow even for a long daisy chain across saved batches.
    a.node = a.node or { pos = a.pos }
    b.node = b.node or { pos = b.pos }
    local link = { a = a.node, b = b.node, i = w[2], j = w[4] }
    a.links[#a.links + 1] = link
    if a ~= b then
      b.links[#b.links + 1] = link
    end
  end
  for _, task in ipairs(queue) do
    st.queue[#st.queue + 1] = task
  end
  return {
    started = true,
    direct = true,
    queued = #st.queue,
    targets = #bp.entities,
    need = need,
    x = at.x,
    y = at.y,
  },
    ("Building %d parts directly at (%g, %g). Parts: %s."):format(#bp.entities, at.x, at.y, S.list(need))
end
local function intact(p, row, z)
  local e = row.entity
  return L.allowed(p, e, z)
    and e.position.x == row.pos.x
    and e.position.y == row.pos.y
    and e.direction == row.built_direction
    and W.fingerprint(e) == row.fingerprint
end
function D.place(p, row, q, inv, spec, z)
  if not site(p, row, z) then
    return "occupied"
  end
  local arg = params(p, row)
  if not p.surface.can_place_entity(arg) then
    row.retry = game.tick + 120
    return "blocked"
  end
  arg.recipe, arg.type, arg.fast_replace = row.recipe, row.belt_end, false
  local stack = inv.find_item_stack({ name = spec.name, quality = spec.quality })
  if not stack then
    return "skip"
  end
  if stack.is_item_with_entity_data then
    arg.item = stack
  end
  local e
  local ok, err = pcall(function()
    e = assert(p.surface.create_entity(arg))
    assert(e.valid and e.position.x == row.pos.x and e.position.y == row.pos.y)
    if stack.health < 1 and e.health then
      e.health = math.min(e.health, e.max_health * stack.health)
    end
    if row.recipe then
      local recipe = e.get_recipe()
      assert(recipe and recipe.name == row.recipe)
    end
    W.configure(e, row.control)
    if row.node then
      row.node.fingerprint = W.fingerprint(e)
    end
  end)
  if not ok then
    log("[Engineer] Direct construction failed: " .. tostring(err))
    if e and e.valid then
      e.destroy()
    end
    return "rejected"
  end
  if stack and stack.is_item_with_entity_data and row.count == 1 then
    stack.count = stack.count - 1
  else
    assert(inv.remove(spec) == row.count)
  end
  if row.node then
    row.node.entity, row.node.built_direction = e, e.direction
  end
  F.changed(e)
  for _, link in ipairs(row.links) do
    local a, b = link.a, link.b
    if (a == row.node or a.finished) and (b == row.node or b.finished) then
      local success, wired = pcall(function()
        return intact(p, a, z) and intact(p, b, z) and W.wire(a.entity, link.i, b.entity, link.j, false)
      end)
      if success and wired then
        a.fingerprint, b.fingerprint = W.fingerprint(a.entity), W.fingerprint(b.entity)
        q.connected = q.connected + 1
      else
        q.failures = q.failures + 1
      end
    end
  end
  return "built", e
end
return D
