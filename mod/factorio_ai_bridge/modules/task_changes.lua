-- The target is an absolute total. Keep paid work and adjust only unfinished
-- placements or future procurement. IDs and revisions survive saves and pauses.
local A = require("modules.agent_controller")
local S = require("modules.materials")
local R = {}
local Goals = require("modules.goals")

local function identify(job)
  if not job.edit_id then
    storage.companion_task_serial = (storage.companion_task_serial or 0) + 1
    job.edit_id, job.version = storage.companion_task_serial, 1
  end
end

-- One placement may span any number of scheduler batches.
function R.close(q)
  if not q.group then
    return
  end
  local built = q.group.built or {}
  for _, row in ipairs(q.rows) do
    if row.completed and not row.utility then
      built[row.name] = (built[row.name] or 0) + 1
    end
  end
  q.group.built = built
end

function R.replacement(p, row)
  if row.tile then
    return p.surface.get_tile(row.pos).name == row.name
  end
  local e = p.surface.find_entities_filtered({
    name = row.name,
    position = row.pos,
    radius = 0.05,
    quality = row.quality or "normal",
    force = p.force,
    limit = 1,
  })[1]
  return e and e.force == p.force and e.quality.name == (row.quality or "normal") and e or nil
end

local editable = { craft = true, bring = true, hand = true, fetch = true, collect = true, belt = true }
local function collect(p)
  local work = storage.companion_work
  local plans = storage.companion_blueprints
  local rows, index = {}, {}
  local active = work and work.owner == p.index and work.order
  local c = A.entity_of("main")
  local function target(job, item, action, center)
    identify(job)
    index[job] = index[job] or {}
    if not index[job][item] then
      local row = {
        id = job.edit_id,
        version = job.version,
        item = item,
        action = action,
        built = 0,
        remaining = 0,
        x = center.x,
        y = center.y,
        active = false,
      }
      local entry = { view = row, job = job }
      index[job][item] = entry
      rows[#rows + 1] = entry
    end
    return index[job][item]
  end
  local function order(o)
    if not o or o.surface ~= p.surface.name or not editable[o.action] then
      return
    end
    for _, request in ipairs(o.requests or { o }) do
      local v = target(o, request.item, o.action, o.center).view
      v.active = o == active
      v.count = (v.count or 0) + request.count
      v.maximum = math.max(v.count, 500)
      if o.gift then
        v.built = o.delivered or 0
      elseif o.started_at and c and o.need[v.item] then
        v.built =
          math.min(v.count, math.max(0, v.count + S.amount(c.get_main_inventory(), v.item) - o.need[v.item]))
      end
      v.remaining = v.count - v.built
    end
  end
  if work and work.owner == p.index then
    order(active)
    for _, e in ipairs(work.queue or {}) do
      order(e.order)
    end
  end
  if plans and plans.owner == p.index then
    for _, q in ipairs(plans.queue) do
      if q.force == p.force and q.surface == p.surface.name then
        q.group = q.group or {}
        for _, r in ipairs(q.rows) do
          if not r.utility then
            local e = target(q.group, r.name, q.direct and "build" or "ghost", q.center)
            local v = e.view
            if not e.parts then
              e.parts = {}
              v.built = (q.group.built or {})[r.name] or 0
            end
            if active and active.project == q then
              v.active = true
            end
            if r.finished then
              if r.completed or (r.completed == nil and R.replacement(p, r)) then
                v.built = v.built + 1
              end
            elseif not r.direct and not r.ghost.valid then
              if R.replacement(p, r) then
                v.built = v.built + 1
              end
            elseif not r.held or (not (q.service and q.service.next) and (r.direct or not plans.seen[r.id])) then
              local part = { row = r, q = q, index = #e.parts + 1 }
              e.parts[#e.parts + 1] = part
              if not r.held then
                v.remaining = v.remaining + 1
              end
              if active and active.target == r then
                e.preferred = part
              end
            end
            v.maximum = v.built + #e.parts
            v.count = v.built + v.remaining
          end
        end
      end
    end
  end
  return rows
end

function R.list(p, a)
  local skip = a.offset or 0
  local out = { total = 0, rows = {} }
  for _, e in ipairs(collect(p)) do
    if not e.parts or #e.parts > 0 then
      out.total = out.total + 1
      if out.total > skip and #out.rows < 48 then
        out.rows[#out.rows + 1] = e.view
      end
    end
  end
  if skip + 48 < out.total then
    out.next_offset = skip + 48
  end
  return out
end

local function replan(o, smaller)
  o.notice, o.assessed, o.missing, o.retry = nil, nil, nil, 0
  if o.bench and smaller then
    o.bench.remaining = 0
  end
  if o.bench or o.cook then
    return
  end
  if o.tools then
    o.tools, o.portable, o.portable_machine, o.portable_rate, o.portable_size = nil, nil, nil, nil, nil
  end
  if o.project then
    o.target, o.need = nil, {}
  end
  if not o.started_at then
    return
  end
  o.stage = "preparing"
  local s, a = storage.companion_work, storage.agents and storage.agents.main
  if not a or not s or s.order ~= o or a.ride or s.rendezvous then
    return
  end
  local t = a.task or a.tasks[1]
  if
    t
    and not t.rendezvous
    and (t.mate_follow or (t.mate and (t.kind == "goto" or t.kind == "mate_pickup")))
    and #a.tasks == (a.task and 0 or 1)
  then
    A.clear("main")
  end
end

local function resize(e, remaining)
  local smaller = remaining < e.view.remaining
  local plans = storage.companion_blueprints
  local function keep(part)
    local r, q = part.row, part.q
    local omit = remaining == 0
    if not omit then
      remaining = remaining - 1
    end
    if (r.held == true) == omit then
      return
    end
    local delta = omit and -1 or 1
    q.omitted = (q.omitted or 0) - delta
    local n = (q.bill[r.item] or 0) + delta * r.count
    q.bill[r.item] = n > 0 and n or nil
    r.held = omit
    if not r.direct then
      plans.seen[r.id] = not omit or nil
    end
  end
  -- Preserve the current site, then keep a continuous section near the
  -- last placement. An increase only reactivates previously released rows.
  local pos = e.preferred and e.preferred.row.pos or e.job.last
  for _, part in ipairs(e.parts) do
    local at = part.row.pos
    part.distance = pos and ((pos.x - at.x) ^ 2 + (pos.y - at.y) ^ 2) or 0
  end
  table.sort(e.parts, function(a, b)
    if (a.row.held == true) ~= (b.row.held == true) then
      return not a.row.held
    end
    if a.distance ~= b.distance then
      return a.distance < b.distance
    end
    return a.index < b.index
  end)
  for _, part in ipairs(e.parts) do
    keep(part)
  end
  local s = storage.companion_work
  local function reset(o)
    if o and o.project and o.project.group == e.job then
      replan(o, smaller)
    end
  end
  if s then
    reset(s.order)
    for _, entry in ipairs(s.queue or {}) do
      reset(entry.order)
    end
  end
end

-- Only trim our own last product, never dependencies, a joined order or a
-- different character's crafting queue. Factorio refunds cancelled inputs.
local function trim(o, item, n)
  local work, a = storage.companion_work, storage.agents.main
  if not work or work.order ~= o or not a then
    return
  end
  local t, c = a.task or a.tasks[1], A.entity_of("main")
  if not c or not t or not t.mate or t.kind ~= "craft" or t.recipe ~= item then
    return
  end
  local _, yield = S.recipe(c.force, item, "character")
  if not yield then
    return
  end
  local runs = math.ceil(n / yield)
  if not t.started then
    if runs > 0 then
      t.count = math.min(t.count, runs)
    elseif not a.ride and #a.tasks == (a.task and 0 or 1) then
      A.clear("main")
    end
  elseif t.started_count and c.crafting_queue_size == 1 then
    local row = c.crafting_queue[1]
    if row.recipe == item and row.count > runs and row.count <= t.started_count then
      local excess = row.count - runs
      c.cancel_crafting({ index = 1, count = excess })
      t.started_count = t.started_count - excess
    end
  end
end

local function revise_order(o, v, count)
  local item = v.item
  local delta = count - v.count
  if o.gift then
    o.count = count
    if o.action == "bring" then
      o.need[item] = count - v.built
    end
  else
    local n = o.need[item] + delta
    if n > 10000 then
      return false
    end
    o.need[item] = n
    if o.requests then
      local updated, seen = {}, false
      for _, j in ipairs(o.requests) do
        if j.item ~= item then
          updated[#updated + 1] = j
        elseif not seen then
          updated[#updated + 1] = { item = item, count = count }
          seen = true
        end
      end
      o.requests, o.replan = updated, true
    end
    if o.item == item then
      o.count = count
    end
  end
  if delta < 0 and o.action == "craft" then
    trim(o, item, count - v.built)
  end
  replan(o, delta < 0)
  return true
end

function R.revise(p, a)
  for _, e in ipairs(collect(p)) do
    local v = e.view
    if v.id == a.id and v.item == a.item then
      if v.version ~= a.version then
        return { error = "task_changed" }
      end
      if type(a.count) ~= "number" or a.count % 1 ~= 0 or a.count < 1 or a.count > v.maximum then
        return { error = "task_range", maximum = v.maximum, built = v.built }
      end
      local count = math.max(v.built, a.count)
      if v.count ~= count then
        if e.parts then
          resize(e, count - v.built)
        elseif not revise_order(e.job, v, count) then
          return { error = "task_range" }
        end
        e.job.version = e.job.version + 1
      end
      local released = v.action == "ghost" and math.max(0, v.count - count) or 0
      local report = ("Task #%d: %s %d -> %d. Done %d, remaining %d."):format(
        v.id,
        v.item,
        v.count,
        a.count,
        v.built,
        count - v.built
      )
      if v.built > a.count then
        report = report .. " Kept finished work."
      end
      if released > 0 then
        report = report .. " Ghosts remain available to robots."
      end
      Goals.correct(p, e.job, report, v.item, a.count)
      return {
        updated = true,
        id = v.id,
        version = e.job.version,
        item = v.item,
        previous = v.count,
        count = count,
        requested = a.count,
        built = v.built,
        remaining = count - v.built,
        surplus = count - a.count,
        released = released,
      },
        report
    end
  end
  return { error = "task_changed" }
end

function R.describe(p)
  local lines = {}
  for _, v in ipairs(R.list(p, {}).rows) do
    lines[#lines + 1] = ("#%d %s %s %d/%d"):format(v.id, v.action, v.item, v.built, v.count)
  end
  return #lines > 0 and ("\n" .. table.concat(lines, "\n") .. "\nlimit #ID COUNT ITEM") or ""
end

-- Deterministic short command for a single clear target, even offline. Only
-- changes remaining work. Ambiguous natural language goes to the agent.
function R.command(p, text)
  text = text:gsub("[%.!]+$", "")
  local word, rest = text:match("^(%S+)%s+(.+)$")
  if word ~= "хватит" and word ~= "достаточно" and word ~= "limit" then
    return
  end
  local id, tail = rest:match("^#(%d+)%s+(.+)$")
  local n, item = (tail or rest):match("^(%d+)%s*([^%s]*)$")
  if not n then
    return
  end
  local match, best, tied
  for _, e in ipairs(collect(p)) do
    local v = e.view
    if
      (not id or v.id == tonumber(id))
      and (not e.parts or #e.parts > 0)
      and (
        item == ""
        or item == v.item
        or (item == "турелей" or item == "turrets") and v.item:match("%-turret$")
      )
    then
      local score = v.active and 2 or 1
      if not best or score > best then
        match, best, tied = v, score, false
      elseif score == best then
        tied = true
      end
    end
  end
  if not match or tied then
    if id or tied then
      return "Choose one task with limit #ID COUNT ITEM." .. R.describe(p)
    end
    return
  end
  match.count = tonumber(n)
  local res, report = R.revise(p, match)
  return report or ("Choose a total from 1 to %d for %s."):format(res.maximum or match.maximum, match.item)
end
return R
