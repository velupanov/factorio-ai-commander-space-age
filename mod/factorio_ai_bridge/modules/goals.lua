-- One player's objective is part of the save. Only the game issues a continuation
-- turn, after all orders attached to this step have left the physical queues.
local G = {}
local function get(p)
  return storage.companion_goals and storage.companion_goals[p.index]
end
local function valid(text)
  return type(text) == "string" and #text <= 480 and text:find("%S") and not text:find("[%c%[%]]")
end
local function active(p, g)
  return g and g.status == "active" and g.surface == p.surface.index and g.force == p.force.index
end
local function running(g)
  local function tagged(o)
    while o do
      if o.goal_id == g.id or (o.project and o.project.goal_id == g.id) then
        return true
      end
      o = o.parent
    end
  end
  local s = storage.companion_work or {}
  if tagged(s.order) then
    return true
  end
  for _, entry in ipairs(s.queue or {}) do
    if tagged(entry.order) then
      return true
    end
  end
  for _, o in ipairs(s.monitors or {}) do
    if tagged(o) then
      return true
    end
  end
  local b = storage.companion_blueprints
  for _, q in ipairs(b and b.queue or {}) do
    if q.goal_id == g.id then
      return true
    end
  end
  return false
end

function G.snapshot(p)
  local g = get(p)
  if not g then
    return nil
  end
  return {
    id = g.id,
    version = g.version,
    title = g.title,
    steps = g.steps,
    step = g.step,
    completed = g.completed,
    status = g.status,
    reason = g.reason,
    surface = g.surface,
    running = running(g),
    here = g.surface == p.surface.index and g.force == p.force.index,
    current_limit = g.current_limit,
    updates = g.updates,
    reports = g.reports,
    rounds = g.rounds,
  }
end
function G.describe(p)
  local g = get(p)
  if not g then
    return "No saved goal."
  end
  local header = ("Goal %d/%d (%s)  %s"):format(g.step, #g.steps, g.status, g.title)
  local lines = { header }
  for i, name in ipairs(g.steps) do
    local prefix = g.completed[i] and "OK" or i == g.step and ">" or "  "
    lines[#lines + 1] = ("%s %d. %s"):format(prefix, i, name)
    if g.completed[i] then
      lines[#lines + 1] = "    " .. g.completed[i]
    end
  end
  for _, note in ipairs(g.updates) do
    lines[#lines + 1] = note
  end
  if g.reason then
    lines[#lines + 1] = g.reason
  end
  return table.concat(lines, "\n"), header, g.current_limit or g.steps[g.step]
end
local function state(g, status, reason)
  g.status, g.reason, g.version = status, reason, g.version + 1
end
function G.pause(p, reason)
  local g = get(p)
  if g and g.status ~= "done" then
    state(g, "paused", reason)
  end
end
function G.review(p, o)
  local g = get(p)
  if g and o and o.goal_id == g.id then
    state(g, "review", "Awaiting local approval.")
  end
end
function G.review_result(p, o, accepted)
  local g = get(p)
  if g and g.status == "review" and o and g.id == o.goal_id then
    if accepted then
      state(g, "active")
    else
      G.pause(p, "Review ended. Check the site before resuming.")
    end
  end
end
function G.restore(p)
  local g = get(p)
  if g and g.status == "review" then
    G.pause(p, "Approval expired. Resume to prepare a new proposal.")
  end
end
function G.current(p, answer)
  local g = get(p)
  return answer and active(p, g) and answer.goal_id == g.id and answer.goal_step == g.step and g.id or nil
end
local function attach(g, answer)
  answer.goal_id, answer.goal_step = g.id, g.step
end
function G.event(p)
  local g = get(p)
  if not active(p, g) or running(g) then
    return
  end
  -- Persist the budget before a network call. Reloads and lost replies must
  -- never turn a blocked job into a continuous stream of paid model calls.
  if g.rounds >= 4 then
    G.pause(p, "No verified progress after four checks. Review the current step and resume.")
    return
  end
  g.rounds = g.rounds + 1
  return {
    question = "Check the current step of my saved goal and continue it.",
    goal_turn = true,
    player = p.name,
  }
end
function G.open(p, answer, event)
  if event.goal_turn then
    answer.goal_turn = true
    attach(get(p), answer)
  end
end
function G.close(p, answer, failed)
  if not G.current(p, answer) then
    return
  end
  local g = get(p)
  if not running(g) and (failed or not (answer.goal_work or answer.goal_advanced or answer.goal_scheduled)) then
    G.pause(
      p,
      failed and "Response interrupted. Check the step before resuming."
        or "No further work submitted. See the latest reply."
    )
  end
end
function G.note(owner, o, text)
  local g = storage.companion_goals and storage.companion_goals[owner]
  if g and o and type(text) == "string" and (o.goal_id == g.id or (o.project and o.project.goal_id == g.id)) then
    if #g.reports == 6 then
      table.remove(g.reports, 1)
    end
    local last = math.min(480, #text)
    while last > 0 and text:sub(last + 1, last + 1):match("[\128-\191]") do
      last = last - 1
    end
    g.reports[#g.reports + 1] = text:sub(1, last):gsub("[%c%[%]]", " ")
  end
end
function G.correct(p, job, report, item, count)
  local g = get(p)
  if not g or g.id ~= job.goal_id then
    return
  end
  if #g.updates == 24 then
    table.remove(g.updates, 1)
  end
  g.current_limit = ("Updated total for #%d   %d %s"):format(job.edit_id, count, item)
  g.updates[#g.updates + 1] = ("Step %d. %s"):format(g.step, report)
  g.version = g.version + 1
end

local function steps(list, offset)
  if type(list) ~= "table" or #list < 1 or #list + offset > 24 then
    return false
  end
  for i = 1, #list do
    if not valid(list[i]) then
      return false
    end
  end
  return true
end
function G.edit(p, answer, a)
  local op, g = a.op, get(p)
  local auto = answer.goal_turn and #(answer.steering or {}) == 0
  if (g and (a.id ~= g.id or a.version ~= g.version)) or (not g and (a.id or a.version)) then
    return { error = "goal_changed" }
  end
  if op == "start" then
    if auto or (g and g.status ~= "done") then
      return { error = "goal_exists" }
    end
    if not valid(a.title) or not steps(a.steps, 0) then
      return { error = "goal_fields" }
    end
    storage.companion_goals = storage.companion_goals or {}
    storage.companion_goal_serial = (storage.companion_goal_serial or 0) + 1
    g = {
      id = storage.companion_goal_serial,
      title = a.title,
      steps = a.steps,
      step = 1,
      surface = p.surface.index,
      force = p.force.index,
      status = "active",
      version = 1,
      updates = {},
      reports = {},
      completed = {},
      rounds = 0,
    }
    storage.companion_goals[p.index] = g
  elseif
    not g
    or g.status == "done"
    or g.status == "review"
    or g.surface ~= p.surface.index
    or g.force ~= p.force.index
  then
    return { error = "goal_unavailable" }
  elseif op == "pause" and valid(a.reason) then
    G.pause(p, a.reason)
  elseif op == "resume" and not auto and g.status == "paused" then
    g.rounds = 0
    state(g, "active")
  elseif op == "update" and not auto and steps(a.steps, g.step - 1) then
    -- Replacing the unfinished suffix cannot erase verified steps or undo work.
    for i = #g.steps, g.step, -1 do
      g.steps[i] = nil
    end
    for _, v in ipairs(a.steps) do
      g.steps[#g.steps + 1] = v
    end
    g.version, g.rounds = g.version + 1, 0
  elseif op == "advance" and active(p, g) and valid(a.evidence) and not answer.goal_advanced then
    if running(g) then
      return { error = "goal_busy" }
    end
    g.completed[g.step] = a.evidence
    g.current_limit = nil
    answer.goal_advanced = true
    if g.step == #g.steps then
      state(g, "done")
    else
      g.step, g.rounds, g.reports = g.step + 1, 0, {}
      state(g, "active")
    end
  elseif op ~= "work" or not active(p, g) then
    return { error = "goal_fields" }
  end
  if op == "start" or op == "resume" or op == "update" then
    answer.goal_scheduled = true
  end
  attach(g, answer)
  return { goal = G.snapshot(p) }
end
function G.local_command(p, cmd)
  local g = get(p)
  if cmd == "goal" or cmd == "цель" or cmd == "план" then
    return (G.describe(p))
  end
  if cmd == "pause goal" or cmd == "пауза цели" then
    if not g or g.status == "done" then
      return (G.describe(p))
    end
    G.pause(p, "Paused by player. Accepted orders may finish.")
    return "Goal paused. Accepted orders may finish.", true
  elseif cmd == "clear goal" or cmd == "сбросить цель" then
    if not g then
      return "No saved goal."
    end
    storage.companion_goals[p.index] = nil
    return "Goal cleared. Accepted orders may finish.", true
  elseif cmd == "resume goal" or cmd == "продолжи цель" or cmd == "продолжить цель" then
    if not g or g.status ~= "paused" then
      return (G.describe(p))
    end
    if g.surface ~= p.surface.index or g.force ~= p.force.index then
      return "Return to the goal surface and force first."
    end
    state(g, "active")
    g.rounds = 0
    return "Goal resumed. I will check the current step."
  end
end
return G
