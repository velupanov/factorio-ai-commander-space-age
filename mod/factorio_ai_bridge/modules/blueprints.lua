-- Native blueprint placement and shared, save-backed ghost projects.
-- Keep references to actual ghosts. A replacement in the same square is
-- never an instruction to rebuild, upgrade or edit the replacement.
local util = require("modules.util")
local F = require("modules.factory_state")
local S = require("modules.materials")
local Scanner = require("modules.scanner")
local World = require("modules.world_map")
local Draft = require("modules.blueprint_draft")
local Changes = require("modules.task_changes")
local Direct = require("modules.direct_build")
local Turrets = require("modules.turret_service")
local P = { turret_scan = Turrets.scan, reset_drafts = Draft.reset, parts = Draft.parts }
-- Bound the amount of work scanned per engineer step, never the number of ghosts.
local PROJECT_BATCH = 256
local function state(p)
  local st = storage.companion_blueprints
  if st and st.owner == p.index then
    return st
  end
end
function P.enable(p)
  if not state(p) then
    storage.companion_blueprints = { owner = p.index, queue = {}, seen = {}, auto = true }
  end
  return state(p)
end
function P.stop(p)
  local st = state(p)
  if st then
    st.queue, st.seen, st.stamp = {}, {}, nil
  end
end
local function zones(p)
  return Scanner.read_map_tags({ surface = p.surface.name }).no_ai
end
local function selected(p, slot)
  local stack
  if slot then
    local inv = p.get_main_inventory()
    if inv and slot >= 1 and slot <= #inv and math.floor(slot) == slot then
      stack = inv[slot]
    end
  else
    stack = p.cursor_record or p.cursor_stack
  end
  for i = 1, 16 do
    if not stack or not stack.valid then
      return
    end
    if stack.object_name == "LuaRecord" then
      if stack.type == "blueprint" then
        return stack
      end
      if stack.type ~= "blueprint-book" then
        return
      end
      stack = stack.contents[stack.get_active_index(p)]
    else
      if not stack.valid_for_read then
        return
      end
      if stack.is_blueprint then
        return stack
      end
      if not stack.is_blueprint_book then
        return
      end
      local index = stack.active_index
      stack = index and stack.get_inventory(defines.inventory.item_main)[index]
    end
  end
end
local function describe(stack)
  if not stack or not stack.is_blueprint_setup() then
    return
  end
  local total = stack.get_blueprint_entity_count()
  local need = {}
  for _, item in pairs(stack.cost_to_build or {}) do
    need[item.name] = (need[item.name] or 0) + item.count
  end
  return { total = total, need = need }
end
function P.snapshot(p)
  local st = state(p)
  local out =
    { editable = true, circuits = true, auto = not st or st.auto, queued = st and #st.queue or 0, slots = {} }
  local live = World.tools.ghost_search(p, {})
  out.ghosts = {
    total = live.total,
    tiles = live.tiles,
    tracked = live.tracked,
    by_name = live.by_name,
    need = live.need,
    rows = {},
  }
  for i = 1, math.min(8, #live.rows) do
    out.ghosts.rows[i] = live.rows[i]
  end
  local project = st and st.queue[1]
  if project then
    out.total, out.built, out.skipped = project.total - (project.omitted or 0), project.built, project.skipped
    out.direct = project.direct
    out.x, out.y = project.center.x, project.center.y
    out.need = project.bill
  end
  -- Send only counts and slot numbers, never blueprint strings, labels or tags.
  local ok, held = pcall(function()
    return describe(selected(p))
  end)
  if ok then
    out.cursor = held
  end
  local inv = p.get_main_inventory and p.get_main_inventory()
  if inv then
    for i = 1, #inv do
      if #out.slots >= 12 then
        break
      end
      local v = inv[i]
      if v.valid_for_read and (v.is_blueprint or v.is_blueprint_book) then
        local good, row = pcall(function()
          return describe(selected(p, i))
        end)
        if good and row then
          row.slot = i
          out.slots[#out.slots + 1] = row
        end
      end
    end
  end
  return out
end

local function project(p, center)
  return {
    center = center,
    surface = p.surface.name,
    force = p.force,
    rows = {},
    bill = {},
    total = 0,
    built = 0,
    skipped = 0,
  }
end
local function add(p, st, q, g)
  if
    not g.valid
    or (g.type ~= "entity-ghost" and g.type ~= "tile-ghost")
    or g.surface ~= p.surface
    or g.force ~= p.force
    or not g.unit_number
    or st.seen[g.unit_number]
  then
    return
  end
  local tile = g.type == "tile-ghost"
  local part = (g.ghost_prototype.items_to_place_this or {})[1]
  if not part or (not tile and g.tags and g.tags.fai_job) then
    q.skipped = q.skipped + 1
    return
  end
  local item, n = part.name, part.count or 1
  st.seen[g.unit_number] = true
  q.rows[#q.rows + 1] = {
    ghost = g,
    tile = tile,
    quality = tile and "normal" or g.quality.name,
    id = g.unit_number,
    pos = g.position,
    name = g.ghost_name,
    item = item,
    count = n,
  }
  q.total = q.total + 1
  q.bill[item] = (q.bill[item] or 0) + n
end
-- The player may paste hundreds of ghosts in a single tick. Group by
-- placement, never sweep up unrelated death ghosts or script-created work.
function P.before(p, e)
  local st = state(p)
  if not st or not st.auto then
    return
  end
  st.stamp = nil
  if p.is_cursor_blueprint() then
    st.stamp = { tick = e.tick, center = e.position }
  end
end
function P.placed(p, e)
  local st = state(p)
  if not st or not st.auto or (e.entity.type ~= "entity-ghost" and e.entity.type ~= "tile-ghost") then
    return
  end
  local stamp = st.stamp
  if not stamp or stamp.tick ~= e.tick then
    -- on_built_entity already identifies the placing player. Shift-click,
    -- pipette and remote-view ghosts may have no blueprint on the cursor.
    stamp = { tick = e.tick, center = e.entity.position }
    st.stamp = stamp
  end
  local q = stamp.project
  if not q or q.total >= PROJECT_BATCH then
    q = project(p, stamp.center)
    stamp.group = stamp.group or {}
    q.group = stamp.group
    stamp.project = q
  end
  local empty = q.total == 0
  add(p, st, q, e.entity)
  if empty and q.total > 0 then
    st.queue[#st.queue + 1] = q
  end
end

local function anchor(p, a)
  if not a.x and not a.y then
    return p.position
  end
  if type(a.x) ~= "number" or type(a.y) ~= "number" then
    return
  end
  local pos = { x = a.x, y = a.y }
  if math.abs(pos.x) < 1000000 and math.abs(pos.y) < 1000000 then
    return pos
  end
end
-- Exclude occupied sites before invoking the native stamp. Even a normal
-- paste over compatible machines could otherwise copy settings onto them.
local function clear(p, pos, rx, ry, protected)
  local x, y = pos.x, pos.y
  for i = math.floor((x - rx) / 32), math.floor((x + rx) / 32) do
    for j = math.floor((y - ry) / 32), math.floor((y + ry) / 32) do
      if not p.force.is_chunk_charted(p.surface, { i, j }) then
        return false
      end
    end
  end
  for _, v in pairs(protected) do
    local b = v.box
    if x + rx >= b[1] and x - rx < b[3] and y + ry >= b[2] and y - ry < b[4] then
      return false
    end
  end
  for _, e in pairs(p.surface.find_entities_filtered({ area = { { x - rx, y - ry }, { x + rx, y + ry } } })) do
    if
      e.type ~= "resource"
      and e.type ~= "character"
      and e.type ~= "corpse"
      and e.type ~= "particle"
      and e.type ~= "smoke"
    then
      return false
    end
  end
  return true
end
function P.read(p, a, preview)
  local ok, value = pcall(Draft.read, p, a, preview, selected, clear, zones)
  if ok then
    return value
  end
  log("[Engineer] Blueprint inspection failed: " .. tostring(value):sub(1, 180))
  return { error = "draft_edit" }
end
local function place(p, a, pos)
  if a.draft then
    return Draft.apply(p, a, selected, clear, zones)
  end
  local stack = selected(p, a.slot)
  if not stack or not stack.is_blueprint_setup() then
    return nil, "blueprint"
  end
  local total = stack.get_blueprint_entity_count()
  local tiles = stack.get_blueprint_tiles() or {}
  if total < 1 and not next(tiles) then
    return nil, "blueprint_size"
  end
  local rx, ry = 0, 0
  for _, v in pairs(tiles) do
    rx = math.max(rx, math.abs(v.position.x) + 1)
    ry = math.max(ry, math.abs(v.position.y) + 1)
  end
  for _, v in ipairs(stack.get_blueprint_entities() or {}) do
    local proto = prototypes.entity[v.name]
    if not proto then
      return nil, "blueprint_size"
    end
    local pad = math.max(proto.tile_width, proto.tile_height) / 2 + 1
    rx = math.max(rx, math.abs(v.position.x) + pad)
    ry = math.max(ry, math.abs(v.position.y) + pad)
  end
  local protected = zones(p)
  for _, delta in
    ipairs(a.x and { { 0, 0 } } or {
      { 1, 0 },
      { 0, 1 },
      { -1, 0 },
      { 0, -1 },
      { 1, 1 },
      { -1, 1 },
      { -1, -1 },
      {
        1,
        -1,
      },
    })
  do
    local at = { x = pos.x + delta[1] * math.ceil(rx + 4), y = pos.y + delta[2] * math.ceil(ry + 4) }
    if clear(p, at, rx, ry, protected) then
      local ghosts = stack.build_blueprint({
        surface = p.surface,
        force = p.force,
        position = at,
        build_mode = defines.build_mode.normal,
        raise_built = true,
      })
      if ghosts and #ghosts > 0 then
        return ghosts, at
      end
    end
  end
  return nil, "conflict"
end

function P.submit(p, a)
  local st = P.enable(p)
  if a.op == "on" or a.op == "off" then
    st.auto, st.stamp = a.op == "on", nil
    return { started = true, auto = st.auto },
      st.auto and "I'll help with your next blueprint." or "Automatic help off for future blueprints."
  end
  if a.op == "connect" then
    return Turrets.submit(p, a, st, project)
  end
  if a.op == "save" then
    return Draft.save(p, a, selected)
  end
  if a.op == "direct" then
    local bp, at = Draft.project(p, a, selected, clear, zones)
    if not bp then
      return { error = at }
    end
    return Direct.submit(p, bp, at, st, project, PROJECT_BATCH, zones(p), a.connect)
  end
  local pos = anchor(p, a)
  if not pos then
    return { error = "range" }
  end
  local ghosts, at
  if a.op == "help" or a.op == "help_all" then
    at = pos
    ghosts = p.surface.find_entities_filtered({
      position = a.op == "help" and at or nil,
      radius = a.op == "help" and 48 or nil,
      type = { "entity-ghost", "tile-ghost" },
      force = p.force,
    })
  elseif a.op == "mark" or a.op == "build" then
    ghosts, at = place(p, a, pos)
    if not ghosts then
      return { error = at }
    end
    if a.op == "mark" then
      return { started = true, marked = #ghosts, x = at.x, y = at.y },
        ("Placed %d ghosts at (%g, %g)."):format(#ghosts, at.x, at.y)
    end
  else
    return { error = "blueprint" }
  end
  local q, first, group = nil, nil, {}
  local targets, already, need = 0, 0, {}
  for _, g in pairs(ghosts) do
    if g.unit_number and st.seen[g.unit_number] then
      already = already + 1
    else
      if not q or q.total >= PROJECT_BATCH then
        q = project(p, a.op == "help_all" and g.position or at)
        q.group = group
        q.connect = a.connect
      end
      local before = q.total
      add(p, st, q, g)
      if q.total > before then
        if before == 0 then
          st.queue[#st.queue + 1] = q
        end
        local row = q.rows[q.total]
        need[row.item] = (need[row.item] or 0) + row.count
        first = first or row.pos
        targets = targets + 1
      end
    end
  end
  if targets == 0 then
    if already > 0 then
      return { started = true, tracked = already, targets = 0 },
        ("Already helping with %d ghosts."):format(already)
    end
    return { error = "no_ghosts", marked = a.op == "build" and #ghosts or nil }
  end
  return {
    started = true,
    queued = #st.queue,
    targets = targets,
    tracked = already,
    need = need,
    x = first.x,
    y = first.y,
  },
    ("Shared blueprint at (%g, %g). %d placements. Parts: %s."):format(first.x, first.y, targets, S.list(need))
end
function P.next_order(p)
  local st = state(p)
  local q
  for _, v in ipairs(st and st.queue or {}) do
    if not v.started and v.surface == p.surface.name and v.force == p.force then
      q = v
      break
    end
  end
  if not q then
    return
  end
  return {
    action = "blueprint",
    surface = q.surface,
    center = q.center,
    radius = 48,
    project = q,
    need = {},
    supply_trip = true,
    handcraft = storage.config.auto_craft ~= false,
    source = storage.config.auto_supply ~= false and "factory" or nil,
  }
end
local function done(st, q, row, built)
  if not row.direct then
    st.seen[row.id] = nil
  end
  row.completed = built == true
  row.finished = true
  if row.node then
    row.node.finished = true
  end
  q.bill[row.item] = q.bill[row.item] - row.count
  if q.bill[row.item] == 0 then
    q.bill[row.item] = nil
  end
  if built then
    if q.group and not row.utility then
      q.group.last = row.pos
    end
    q.built = q.built + 1
  else
    q.skipped = q.skipped + 1
  end
end
local function valid(p, row)
  local g = row.ghost
  return g.valid
    and g.surface == p.surface
    and g.force == p.force
    and g.unit_number == row.id
    and g.ghost_name == row.name
    and (row.tile or g.quality.name == (row.quality or "normal"))
    and g.position.x == row.pos.x
    and g.position.y == row.pos.y
end

-- Pick one available batch at a time. A missing assembler must not keep
-- the engineer from laying the belts another player is waiting for.
function P.choose(p, c, o, say)
  local st, q = state(p), o.project
  o.special, o.quality_source = nil, nil
  local protected, ready, types = zones(p), {}, {}
  -- Pipes and poles are sequential. Skip previously completed runs.
  local s = q.service
  local start = s and s.next or 1
  if s and s.plan and q.rows[start] and not Turrets.valid(p, q, q.rows[start], protected) then
    s.changed = true
  end
  local last = s and s.plan and not s.changed and math.min(start, #q.rows) or #q.rows
  for i = start, last do
    local row = q.rows[i]
    if not row.finished and not row.held then
      if not row.direct and not valid(p, row) then
        local e = Changes.replacement(p, row)
        if e and not row.tile then
          Turrets.track(q, e)
        end
        done(st, q, row, e and true or false)
      elseif
        (row.utility and q.service.changed) or F.protected(row.ghost or { position = row.pos }, protected)
      then
        if row.utility then
          q.service.changed = true
        end
        done(st, q, row, false)
      elseif
        (not row.utility or row.id == q.service.next)
        and (row.retry or 0) <= game.tick
        and (row.direct or row.ghost.is_registered_for_construction())
      then
        local key = row.item .. "/" .. (row.quality or "normal")
        local t = types[key]
        if not t then
          t = { count = 0, distance = math.huge }
          types[key] = t
          ready[#ready + 1] = t
        end
        t.count = row.utility and q.bill[row.item] or t.count + row.count
        local d = util.dist(c.position, row.pos)
        if d < t.distance then
          t.row, t.distance = row, d
        end
      end
    end
  end
  if not next(q.bill) then
    if q.service and Turrets.advance(p, c, q, o, say, protected) then
      return false
    end
    for i, v in ipairs(st.queue) do
      if v == q then
        Changes.close(q)
        table.remove(st.queue, i)
        break
      end
    end
    if q.service then
      return nil, Turrets.report(q)
    end
    if q.direct then
      return nil,
        ("Construction complete. %d built, %d skipped, %d wires connected, %d wire failures."):format(
          q.built,
          q.skipped,
          q.connected,
          q.failures
        )
    end
    return nil,
      ("Shared blueprint complete. %d built together, %d skipped or cancelled."):format(q.built, q.skipped)
  end
  table.sort(ready, function(a, b)
    if a.distance == b.distance then
      return a.row.id < b.row.id
    end
    return a.distance < b.distance
  end)
  local first, chosen
  for _, v in ipairs(ready) do
    local row = v.row
    o.center = row.pos
    if row.quality and row.quality ~= "normal" then
      if c.get_main_inventory().get_item_count({ name = row.item, quality = row.quality }) >= row.count then
        o.need, chosen = {}, row
        break
      end
      o.special = o.special or row
    else
      o.need = { [row.item] = math.min(v.count, 12 * row.count) }
      local plan = S.plan(p, c, o)
      if next(plan.missing) and v.count > row.count then
        o.need[row.item] = row.count
        plan = S.plan(p, c, o)
      end
      if not next(plan.missing) or plan.searching then
        chosen = row
        break
      end
      first = first or row
    end
  end
  if not chosen and o.special then
    local r = o.special
    local src = o.source and S.quality_source(p, c, r, protected)
    if src then
      o.need, o.target, o.center = {}, r, src.position
      o.special = nil
      o.quality_source = src
      return true
    end
    local info = ("Need %d %s (%s quality) at (%g, %g)."):format(r.count, r.item, r.quality, r.pos.x, r.pos.y)
    if o.quality_notice ~= info then
      say(info)
      o.quality_notice = info
    end
  end
  o.target = chosen or first
  if o.target then
    if not chosen then
      o.center, o.need = first.pos, { [first.item] = first.count }
    end
    return true
  end
  o.stage, o.retry = "assisting", game.tick + 120
  return false
end

-- New vehicles have one empty logistics section containing just its index.
local function has_requests(stack)
  local cfg = stack.entity_logistic_sections
  local sections = cfg.sections or {}
  if cfg.trash_not_requested or #sections > 1 then
    return true
  end
  for k in pairs(sections[1] or {}) do
    if k ~= "index" then
      return true
    end
  end
  return false
end

function P.build(p, c, o)
  local row = o.target
  if not row or row.held or row.finished then
    return "skip"
  end
  if
    not row.direct
    and (not valid(p, row) or F.protected(row.ghost, zones(p)) or not row.ghost.is_registered_for_construction())
  then
    return "skip"
  end
  if o.quality_source then
    local src = o.quality_source
    if not src.valid then
      return "skip"
    end
    if util.dist(c.position, src.position) > 4 then
      return "walk"
    end
    S.quality_pickup(p, c, row, src, zones(p))
    return "skip"
  end
  if util.dist(c.position, row.pos) > 4 then
    return "walk"
  end
  local inv = c.get_main_inventory()
  local spec = { name = row.item, quality = row.quality or "normal", count = row.count }
  if inv.get_item_count({ name = row.item, quality = spec.quality }) < row.count then
    return "skip"
  end
  if row.direct then
    local q, z = o.project, zones(p)
    local result, e
    if row.utility and not Turrets.valid(p, q, row, z) then
      result = "occupied"
    else
      result, e = Direct.place(p, row, q, inv, spec, z)
    end
    if result == "built" or result == "occupied" or result == "rejected" then
      if row.utility then
        Turrets.built(q, row, e)
      elseif e then
        Turrets.track(q, e)
      end
      done(state(p), o.project, row, result == "built")
    end
    return result
  end
  -- revive cannot import a mined vehicle's saved equipment or logistics.
  local stack = inv.find_item_stack({ name = row.item, quality = spec.quality })
  if
    stack
    and stack.is_item_with_entity_data
    and (
      stack.grid
      or stack.entity_color
      or stack.entity_label
      or has_requests(stack)
      or not stack.entity_logistics_enabled
      or not stack.entity_request_from_buffers
      or not stack.entity_enable_logistics_while_moving
      or stack.entity_auto_target_with_gunner
      or not stack.entity_auto_target_without_gunner
      or stack.entity_driver_is_gunner
    )
  then
    done(state(p), o.project, row, false)
    return "vehicle_data"
  end
  local health = stack and stack.health
  local ok, items, entity = pcall(function()
    return row.ghost.revive({ raise_revive = true, overflow = inv })
  end)
  if not ok or not items then
    row.retry = game.tick + 600
    return "blocked"
  end
  if stack and stack.is_item_with_entity_data and row.count == 1 then
    stack.count = stack.count - 1
  else
    assert(inv.remove(spec) == row.count)
  end
  -- Native revive retains recipes, directions, circuit settings and item requests.
  if entity and entity.valid then
    if health and health < 1 and entity.health then
      entity.health = math.min(entity.health, entity.max_health * health)
    end
    F.changed(entity)
    Turrets.track(o.project, entity)
  end
  done(state(p), o.project, row, true)
  return "built"
end
return P
