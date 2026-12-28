-- A live change must refer to the exact buildings observed during this link.
local A = require("modules.agent_controller")
local L = require("modules.robot_sites")
local C = require("modules.circuit_logic")
local util = require("modules.util")
local W = {}
local seen = {}
function W.reset()
  seen = {}
end
local function allowed(p, e, z)
  if not e or not e.valid or not e.unit_number or e.type == "entity-ghost" or not L.allowed(p, e, z) then
    return false
  end
  local q = e.position
  return p.force.is_chunk_charted(p.surface, { math.floor(q.x / 32), math.floor(q.y / 32) })
    and (e.prototype.get_max_circuit_wire_distance(e.quality.name) or 0) > 0
end
local function settings(e)
  local k = C.kind(e.name)
  if not k then
    return
  end
  local cb = e.get_control_behavior()
  if not cb then
    return {}
  end
  if k == "arithmetic" then
    return { arithmetic_conditions = cb.parameters }
  end
  if k == "decider" then
    return { decider_conditions = cb.parameters }
  end
  if k == "selector" then
    return cb.parameters
  end
  if k == "constant" then
    local sections = {}
    for i = 1, cb.sections_count do
      local s = cb.get_section(i)
      sections[i] = { filters = s.filters, group = s.group, active = s.active, multiplier = s.multiplier }
    end
    return { sections = { sections = sections }, is_on = cb.enabled }
  end
  local c = cb.circuit_condition
  if c then
    c.fulfilled = nil
  end
  local r = { circuit_condition = c, circuit_enabled = cb.circuit_enable_disable }
  if e.type == "transport-belt" then
    r.circuit_read_hand_contents, r.circuit_contents_read_mode = cb.read_contents, cb.read_contents_mode
  elseif e.type == "inserter" then
    r.circuit_read_hand_contents, r.circuit_contents_read_mode =
      cb.circuit_read_hand_contents, cb.circuit_hand_read_mode
  end
  return r
end
local function configurable(e, r)
  if C.kind(e.name) ~= "constant" then
    return true
  end
  local list = r.sections and r.sections.sections or {}
  local s = list[1]
  return not s or #list == 1 and (not s.group or s.group == "") and s.active and s.multiplier == 1
end
-- Also used on newly constructed entities, before they are connected.
function W.configure(e, r)
  if not r then
    return
  end
  local cb = assert(e.get_or_create_control_behavior())
  local k = C.kind(e.name)
  if k == "arithmetic" then
    cb.parameters = r.arithmetic_conditions or {}
  elseif k == "decider" then
    cb.parameters = r.decider_conditions or { conditions = {}, outputs = {} }
  elseif k == "selector" then
    cb.parameters = r
  elseif k == "constant" then
    local s = r.sections and r.sections.sections[1]
    if s then
      local section = cb.get_section(1) or cb.add_section()
      local filters = {}
      for i, f in ipairs(s.filters) do
        filters[i] = f.value and f
          or {
            value = { type = f.type, name = f.name, quality = f.quality, comparator = f.comparator },
            min = f.count,
          }
      end
      section.filters = filters
    elseif cb.sections_count > 0 then
      cb.remove_section(1)
    end
    cb.enabled = r.is_on ~= false
  elseif k == "gate" then
    if r.circuit_enabled ~= nil then
      cb.circuit_condition = r.circuit_condition
      cb.circuit_enable_disable = r.circuit_enabled
    end
    if r.circuit_read_hand_contents ~= nil then
      if e.type == "transport-belt" then
        cb.read_contents = r.circuit_read_hand_contents
        cb.read_contents_mode = r.circuit_contents_read_mode
      else
        cb.circuit_read_hand_contents = r.circuit_read_hand_contents
        cb.circuit_hand_read_mode = r.circuit_contents_read_mode
      end
    end
  else
    error("unsupported behavior")
  end
end
function W.wire(a, i, b, j, remove)
  local src, dst = assert(a.get_wire_connector(i, true)), assert(b.get_wire_connector(j, true))
  if remove then
    return src.disconnect_from(dst)
  end
  return src.can_wire_reach(dst) and src.connect_to(dst, false) and src.is_connected_to(dst)
end
local function edges(e, fn)
  for i, connector in pairs(e.get_wire_connectors(false)) do
    if i >= 1 and i <= 4 then
      for _, v in pairs(connector.connections) do
        local peer = v.target.owner
        if peer and peer.valid and peer.unit_number then
          fn(i, peer, v.target.wire_connector_id, v.origin)
        end
      end
    end
  end
end
local function fingerprint(e)
  local links = {}
  edges(e, function(i, peer, j, origin)
    links[#links + 1] = C.key(e.unit_number, i, peer.unit_number, j) .. ":" .. origin
  end)
  table.sort(links)
  return helpers.table_to_json({ e.position, e.direction, e.quality.name, links, settings(e) })
end
W.fingerprint = fingerprint
local function signals(e, offset)
  local out = {}
  for i, con in pairs(e.get_wire_connectors(false)) do
    if i >= 1 and i <= 4 and con.connection_count > 0 then
      local net = e.get_circuit_network(i)
      if net then
        local row = {
          color = i % 2 == 1 and "red" or "green",
          side = i > 2 and "out" or "in",
          network = net.network_id,
          signals = {},
        }
        local index = 0
        for _, v in pairs(net.signals or {}) do
          index = index + 1
          if #row.signals == 16 then
            row.truncated = true
            break
          end
          if index > offset then
            row.signals[#row.signals + 1] = { signal = C.name(v.signal), count = v.count }
          end
        end
        out[#out + 1] = row
      end
    end
  end
  return out
end
function W.scan(p, a)
  local at = a.x and { x = a.x, y = a.y } or p.position
  local r = a.radius or 24
  if type(r) ~= "number" or r < 1 or r > 64 then
    return { error = "range" }
  end
  local z = L.zones(p)
  local list, known = {}, {}
  for id, v in pairs(seen) do
    if v.expires < game.tick or not v.entity.valid then
      seen[id] = nil
    end
  end
  for _, e in pairs(p.surface.find_entities_filtered({ position = at, radius = r, force = p.force })) do
    if (not a.name or e.name == a.name) and (not a.id or e.unit_number == a.id) and allowed(p, e, z) then
      local active = C.component(e.name)
      if not active and a.connected then
        edges(e, function()
          active = true
        end)
      end
      if active or not a.connected then
        list[#list + 1] = e
      end
    end
  end
  table.sort(list, function(x, y)
    return x.unit_number < y.unit_number
  end)
  local result = { total = #list, rows = {}, wires = {} }
  local offset = a.offset or 0
  for n = offset + 1, math.min(#list, offset + 24) do
    local e = list[n]
    local id = e.unit_number
    seen[id] = { entity = e, owner = p.index, expires = game.tick + 36000 }
    local before = settings(e)
    local row = {
      id = id,
      name = e.name,
      x = e.position.x,
      y = e.position.y,
      direction = e.direction,
      reach = e.prototype.get_max_circuit_wire_distance(e.quality.name),
      logic = C.describe(e.name, before),
      ports = signals(e, a.signal_offset or 0),
    }
    if before and not configurable(e, before) then
      row.managed = true
    end
    result.rows[#result.rows + 1] = row
    edges(e, function(i, b, j)
      local key = C.key(id, i, b.unit_number, j)
      if not known[key] and allowed(p, b, z) then
        local edge = C.edge(id, i, b.unit_number, j)
        if edge then
          result.wires[#result.wires + 1] = edge
          known[key] = true
        end
      end
    end)
  end
  if #list > offset + 24 then
    result.next_offset = offset + 24
  end
  return result
end
function W.prepare(p, o, a)
  local z = L.zones(p)
  local job = { targets = {}, edits = {}, wires = {}, index = 1 }
  local function target(id)
    local v = seen[id]
    if not v or v.owner ~= p.index or v.expires < game.tick or not allowed(p, v.entity, z) then
      return
    end
    local e = v.entity
    if not job.targets[id] then
      job.targets[id] = { entity = e, before = fingerprint(e) }
      job[#job + 1] = e
    end
    return e
  end
  local done = {}
  local function bad(code)
    return nil, { error = code }
  end
  if #(a.edits or {}) > 32 or #(a.wires or {}) > 64 then
    return bad("circuit_logic")
  end
  local changes = {}
  for _, v in ipairs(a.edits or {}) do
    local e = target(v.id)
    if not e then
      return bad("circuit_scan")
    end
    local next_settings = C.compile(e.name, v.logic)
    local before = settings(e)
    if done[v.id] or not next_settings or not before or not configurable(e, before) then
      return bad("circuit_logic")
    end
    job.edits[#job.edits + 1] = { entity = e, after = next_settings, before = before }
    changes[#changes + 1] = ("#%d %s %s"):format(v.id, e.name, helpers.table_to_json(v.logic))
    done[v.id] = true
  end
  for _, w in ipairs(a.wires or {}) do
    local x, y = target(w.from), target(w.to)
    if not x or not y then
      return bad("circuit_scan")
    end
    local i, j = C.port(x.name, w.color, w.source, true), C.port(y.name, w.color, w.target, false)
    if not i or not j or (x == y and i == j) then
      return bad("circuit_wire")
    end
    local key = C.key(w.from, i, w.to, j)
    local already = false
    edges(x, function(k, other, m, origin)
      if k == i and other == y and j == m then
        already = origin == defines.wire_origin.player and true or "managed"
      end
    end)
    if done[key] or already ~= (w.remove == true) then
      return bad("circuit_wire")
    end
    if
      not w.remove
      and util.dist(x.position, y.position)
        > math.min(
          x.prototype.get_max_circuit_wire_distance(x.quality.name),
          y.prototype.get_max_circuit_wire_distance(y.quality.name)
        )
    then
      return bad("circuit_reach")
    end
    done[key] = true
    job.wires[#job.wires + 1] = { x = x, i = i, y = y, j = j, remove = w.remove == true }
    changes[#changes + 1] = ("%s %s #%d/%s to #%d/%s"):format(
      w.remove and "Remove" or "Add",
      w.color,
      w.from,
      i > 2 and "out" or "in",
      w.to,
      j > 2 and "out" or "in"
    )
  end
  if #job == 0 then
    return bad("circuit_logic")
  end
  o.circuit, o.need, o.review, o.center = job, {}, true, job[1].position
  o.description = ("Change %d live devices near (%g, %g). "):format(#job, o.center.x, o.center.y)
    .. table.concat(changes, ". ")
  return o,
    {
      changed = #job,
      settings = #job.edits,
      wires = #job.wires,
      requires_review = true,
      review_reasons = {
        "circuit",
      },
    }
end
function W.current(p, o)
  local z = L.zones(p)
  for _, v in pairs(o.circuit.targets) do
    if not allowed(p, v.entity, z) or fingerprint(v.entity) ~= v.before then
      return false
    end
  end
  return true
end
local function apply(job)
  local undo = {}
  local ok, err = pcall(function()
    for _, v in ipairs(job.edits) do
      undo[#undo + 1] = function()
        W.configure(v.entity, v.before)
      end
      W.configure(v.entity, v.after)
    end
    for _, remove in ipairs({ true, false }) do
      for _, w in ipairs(job.wires) do
        if w.remove == remove then
          assert(W.wire(w.x, w.i, w.y, w.j, remove))
          undo[#undo + 1] = function()
            assert(W.wire(w.x, w.i, w.y, w.j, not w.remove))
          end
        end
      end
    end
  end)
  if ok then
    return ("Updated %d settings and %d wires."):format(#job.edits, #job.wires)
  end
  log("[Engineer] Circuit failed: " .. tostring(err))
  local restored = true
  for i = #undo, 1, -1 do
    if not pcall(undo[i]) then
      restored = false
    end
  end
  return restored and "Game rejected the circuit. Previous settings restored."
    or "Circuit interrupted. Check wiring and settings before retrying."
end
function W.step(p, c, o)
  local job = o.circuit
  if not W.current(p, o) then
    return "Circuit changed. Stopped before editing."
  end
  -- Inspect each endpoint in person. Recheck all settings before committing in one tick.
  while job.index <= #job do
    local e = job[job.index]
    if util.dist(c.position, e.position) > 4 then
      o.stage = "wiring"
      A.enqueue("main", { kind = "goto", mate = true, journey = true, position = e.position, radius = 3 })
      return
    end
    job.index = job.index + 1
  end
  return apply(job)
end
return W
