-- One physical character. Yield it when a machine, the robot network or
-- supply availability determines when the next step can happen.
local Lines = require("modules.production_line")
local Q = {}
function Q.append(s, o, confirmed)
  s.queue = s.queue or {}
  o.previous = nil
  s.queue[#s.queue + 1] = { order = o, confirmed = confirmed == true }
  return #s.queue
end
local function ready(o)
  if o.stage == "waiting" or o.stage == "assisting" or o.stage == "searching" then
    return game.tick >= (o.retry or 0)
  end
  if o.stage == "batch" and o.cook then
    local e = o.cook.station
    return not e.valid
      or not e.is_crafting()
      or not e.get_output_inventory().is_empty()
      or game.tick - o.cook.production_start >= 10800
  end
  return true
end
function Q.schedule(p, s, can_pause, project, say)
  s.monitors = s.monitors or {}
  for i = #s.monitors, 1, -1 do
    local job = s.monitors[i]
    if job.surface == p.surface.name then
      local report = Lines.verify(p, job, say)
      if report then
        say(report)
        table.remove(s.monitors, i)
      end
    end
  end
  local index
  for i, entry in ipairs(s.queue or {}) do
    if entry.order.surface == p.surface.name and ready(entry.order) then
      index = i
      break
    end
  end
  if not index and not project then
    return
  end
  local o = s.order
  if o then
    if not can_pause or o.parent then
      return
    end
    if o.stage == "testing" and o.line then
      s.monitors[#s.monitors + 1] = o
    elseif not ready(o) and not o.refit and not o.blocked then
      s.queue = s.queue or {}
      s.queue[#s.queue + 1] = { order = o, resume = true }
    else
      return
    end
    s.order = nil
  end
  if index then
    return table.remove(s.queue, index)
  end
  return { order = project }
end
function Q.count(s)
  return #(s and s.queue or {}), #(s and s.monitors or {})
end
function Q.list(s)
  local tasks = {}
  local function add(o)
    tasks[#tasks + 1] = {
      action = o.action,
      item = o.item,
      count = o.count,
      stage = o.stage or "queued",
      x = o.center and o.center.x,
      y = o.center and o.center.y,
    }
  end
  if s then
    if s.order then
      add(s.order)
    end
    for _, o in ipairs(s.monitors or {}) do
      add(o)
    end
    for _, entry in ipairs(s.queue or {}) do
      add(entry.order)
    end
  end
  local blueprints = storage.companion_blueprints
  for _, q in ipairs(blueprints and blueprints.queue or {}) do
    if not q.started then
      add({ action = "blueprint", center = q.center, count = q.total })
    end
  end
  return tasks
end
return Q
