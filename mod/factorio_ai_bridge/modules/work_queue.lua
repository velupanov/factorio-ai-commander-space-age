-- One physical character. Yield it when a machine, the robot network or
-- supply availability determines when the next step can happen.
local Lines = require("modules.production_line")
local Materials = require("modules.materials")
local Q = {}
local Goals = require("modules.goals")
-- Never cancel an already paid handcraft, change an assembler, or move
-- another job past a delivery. Replan at the next idle inventory boundary.
function Q.join(s, o, c)
  if o.action ~= "craft" or not c or s.owner == nil then
    return
  end
  local index = #(s.queue or {})
  local current = index > 0 and s.queue[index].order or s.order
  if not current or current.action ~= "craft" or current.surface ~= o.surface or current.source ~= o.source then
    return
  end
  local jobs = current.requests or { { item = current.item, count = current.count } }
  if #jobs >= 32 then
    return
  end
  local old = current.need[o.item] or Materials.amount(c.get_main_inventory(), o.item)
  if old + o.count > 10000 then
    return
  end
  current.goal_id = o.goal_id or current.goal_id
  current.assessed = nil
  if current.version then
    current.version = current.version + 1
  end
  current.requests = jobs
  jobs[#jobs + 1] = { item = o.item, count = o.count }
  current.need[o.item] = old + o.count
  current.notice, current.retry, current.replan = nil, 0, true
  return #jobs, index
end
function Q.start_craft(o, c)
  o.need = {}
  for _, job in ipairs(o.requests or { o }) do
    o.need[job.item] = (o.need[job.item] or Materials.amount(c.get_main_inventory(), job.item)) + job.count
  end
end
function Q.append(s, o, confirmed)
  s.queue = s.queue or {}
  o.previous = nil
  s.queue[#s.queue + 1] = { order = o, confirmed = confirmed == true }
  if o.action == "craft" and s.order then
    s.order.retry = 0
  end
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
        Goals.note(s.owner, job, report)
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
function Q.list(s, c)
  local tasks = {}
  local inv = c and c.get_main_inventory()
  local function add(o)
    if o.action == "craft" then
      local jobs, left, pending = o.requests or { o }, {}, {}
      -- Allocate finished items to the oldest request for each product first.
      -- An order waiting to start has no inventory baseline yet.
      for i = #jobs, 1, -1 do
        local job = jobs[i]
        if inv and o.started_at then
          local n = left[job.item] or math.max(0, o.need[job.item] - Materials.amount(inv, job.item))
          pending[i] = math.min(job.count, n)
          left[job.item] = n - pending[i]
        else
          pending[i] = job.count
        end
      end
      for i, job in ipairs(jobs) do
        tasks[#tasks + 1] = {
          action = "craft",
          item = job.item,
          count = job.count,
          remaining = pending[i],
          stage = pending[i] == 0 and "ready" or (o.locked == job.item and "research" or o.stage or "queued"),
          x = o.center.x,
          y = o.center.y,
        }
      end
      return
    end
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
      add({ action = "blueprint", center = q.center, count = q.total - (q.omitted or 0) })
    end
  end
  return tasks
end
return Q
