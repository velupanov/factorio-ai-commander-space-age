-- One locally approved job at a time. Only approved orders live in the save.
local A = require("modules.agent_controller")
local B = require("modules.builder")
local S = require("modules.materials")
local util = require("modules.util")
local M = {}
local blocks = {
  solar = { "solar-panel", "accumulator", "substation" },
  steam = {
    "boiler",
    "steam-engine",
    "offshore-pump",
    "pipe",
    "transport-belt",
    "inserter",
    "small-electric-pole",
  },
  smelting = { "stone-furnace", "transport-belt", "inserter", "small-electric-pole" },
}
local function integer(n, lo, hi)
  return type(n) == "number" and n >= lo and n <= hi and n == math.floor(n)
end
local function live()
  return A.entity_of("main")
end
local function state()
  return storage.companion_work
end
local function msg(items)
  return next(items) and S.list(items) or "none"
end
local function error_result(code)
  return nil, { error = code }
end

-- One or more separately supplied rows. Inserters face their pickup tile.
local function line(a, x, y)
  local list = {}
  for i = 0, a.count - 1 do
    local function put(name, dx, dy, dir, recipe)
      list[#list + 1] = { n = name, x = x + dx + 0.5, y = y + i * 4 + dy + 0.5, d = dir or 0, r = recipe }
    end
    put("iron-chest", 0, 1)
    put("inserter", 1, 1, 12)
    put("assembling-machine-1", 3, 1, 0, a.item)
    put("inserter", 5, 1, 12)
    put("iron-chest", 6, 1)
    put("small-electric-pole", 1, 0)
    put("small-electric-pole", 5, 0)
  end
  return list
end

local function coverage(p, order)
  local network
  for _, e in ipairs(order.build.entities) do
    local found
    for _, v in pairs(p.surface.find_logistic_networks_by_construction_area({ e.x, e.y }, p.force)) do
      if v.all_construction_robots > 0 and (not network or v == network) then
        found = v
        break
      end
    end
    if not found then
      return nil
    end
    network = found
  end
  local missing = {}
  for name, n in pairs(order.need) do
    local left = n - network.get_item_count({ name = name, quality = "normal" })
    if left > 0 then
      missing[name] = left
    end
  end
  return missing
end

local function inspect(h, p, o, entities)
  local build = {
    mode = (o.bots or not live()) and "ghost" or "character",
    atomic = true,
    agent = "main",
    surface = o.surface,
    entities = entities,
  }
  for _, e in ipairs(entities) do
    local recipe = p.force.recipes[e.n]
    if not recipe or not recipe.enabled then
      return { error = "locked" }
    end
    if math.abs(e.x - p.position.x) > 512 or math.abs(e.y - p.position.y) > 512 then
      return { error = "range" }
    end
  end
  local res = h.check_placement(build)
  if res.preflight.conflict > 0 or not next(res.need) or (o.action == "line" and res.preflight.exists > 0) then
    return { error = "conflict", preflight = res.preflight }
  end
  build.mode, build.dry_run = o.bots and "ghost" or "character", nil
  o.build, o.need = build, res.need
  if o.bots then
    o.missing = coverage(p, o)
    if not o.missing then
      return { error = "robots" }
    end
  end
  return { preflight = res.preflight }
end

local function held(c, item)
  return S.amount(c and c.get_main_inventory(), item)
end
function M.prepare(h, p, a)
  local act, c = a.action, live()
  if act == "stop" then
    return { action = act, surface = p.surface.name, description = "Stop work and stay here." }, {}
  end
  if c and (c.surface ~= p.surface or c.force ~= p.force) then
    return error_result("surface")
  end
  local st = state()
  if
    st
    and st.order
    and (
      st.order.stage ~= "waiting"
      or st.order.parent
      or not (act == "craft" or act == "fetch" or act == "belt" or act == "collect" or act == "line")
    )
  then
    return error_result("busy")
  end
  local o = {
    action = act,
    surface = p.surface.name,
    center = { x = p.position.x, y = p.position.y },
    radius = 48,
    handcraft = storage.config.auto_craft ~= false,
    source = storage.config.auto_supply ~= false and "fetch" or nil,
    bots = a.mode == "bots",
  }
  if
    o.bots
    and act ~= "line"
    and act ~= "solar"
    and act ~= "steam"
    and act ~= "iron-plate"
    and act ~= "copper-plate"
  then
    return error_result("item")
  end
  local res = {}
  if act == "spawn" or act == "follow" then
    o.description = c and "Follow you between jobs." or "Join you empty-handed and follow you between jobs."
    return o, res
  end
  if
    act == "craft"
    or act == "fetch"
    or act == "belt"
    or act == "collect"
    or act == "line"
    or act == "supply"
    or act == "refuel"
  then
    if not S.simple(a.item) or not integer(a.count, 1, act == "line" and 6 or 500) then
      return error_result("item")
    end
    o.item, o.count = a.item, a.count
    if act == "refuel" or act == "supply" then
      if act == "refuel" and a.item ~= "coal" then
        return error_result("item")
      end
      o.destination = S.consumer(p, o)
      if not o.destination then
        return error_result("target")
      end
      o.handcraft = false
      o.need = { [a.item] = a.count }
      local pos = o.destination.position
      o.description = ("Deliver up to %d %s to %s at (%g, %g)."):format(
        a.count,
        a.item,
        o.destination.name,
        pos.x,
        pos.y
      )
    elseif act == "line" then
      if not S.recipe(p.force, a.item, "assembling-machine-1") then
        return error_result("line")
      end
      if a.x ~= nil or a.y ~= nil then
        if not integer(a.x, -1000000, 1000000) or not integer(a.y, -1000000, 1000000) then
          return error_result("range")
        end
        res = inspect(h, p, o, line(a, a.x, a.y))
      else
        local x, y = math.floor(p.position.x), math.floor(p.position.y)
        for _, d in ipairs({
          { 5, 2 },
          { -12, 2 },
          { 5, -10 },
          { -12, -10 },
          { 16, 2 },
          { -24, 2 },
          { 2, 14 },
          {
            2,
            -20,
          },
        }) do
          res = inspect(h, p, o, line(a, x + d[1], y + d[2]))
          if res.error ~= "conflict" then
            break
          end
        end
      end
      o.description = "Build "
        .. a.count
        .. " chest-fed assembler row(s) for "
        .. a.item
        .. ". Feed the west chest and connect power."
    else
      if act == "craft" then
        if not S.recipe(p.force, a.item, "character") then
          return error_result("recipe")
        end
        o.handcraft = true
      else
        o.handcraft, o.source = false, act
      end
      o.need = { [a.item] = held(c, a.item) + a.count }
      local label = ({
        craft = "Handcraft at least",
        fetch = "Fetch from nearby chests:",
        belt = "Take from nearby belts:",
        collect = "Take from machine or line outputs:",
      })[act]
      o.description = label .. " " .. a.count .. " " .. a.item .. "."
    end
  else
    local allowed = (act == "iron-plate" or act == "copper-plate") and blocks.smelting
      or (act == "steam" or act == "solar") and blocks[act]
    assert(
      allowed and o.surface == "nauvis" and type(a.entities) == "table" and #a.entities >= 1 and #a.entities <= 500
    )
    local list = {}
    for _, e in ipairs(a.entities) do
      local valid = false
      for _, name in ipairs(allowed) do
        if e.n == name then
          valid = true
          break
        end
      end
      assert(valid and (not e.d or e.d == 0 or e.d == 4 or e.d == 8 or e.d == 12))
      list[#list + 1] = { n = e.n, x = e.x, y = e.y, d = e.d or 0 }
    end
    res = inspect(h, p, o, list)
    o.description = "Build " .. act .. ". You will need to connect external feeds and power."
  end
  if res.error then
    return nil, res
  end
  if o.build then
    local e = o.build.entities[1]
    o.description = o.description
      .. (" First placement (%g, %g). %s Needs %s."):format(
        e.x,
        e.y,
        o.bots and "Blueprint with construction robots." or "By hand.",
        msg(o.need)
      )
    res.x, res.y = e.x, e.y
  end
  if not o.bots then
    local plan = S.plan(p, c, o)
    o.missing = plan.missing
    res.pickup = plan.pickup
    if o.source == "fetch" then
      o.description = o.description .. " I can use supply chests within 48 tiles."
    end
    if next(plan.pickup) then
      o.description = o.description .. " Collect " .. msg(plan.pickup) .. "."
    end
    if #plan.crafts > 0 then
      o.description = o.description .. " Handcraft unlocked parts."
    end
  end
  if next(o.missing) then
    o.description = o.description
      .. (o.bots and " Missing from robot network: " or " Still needed: ")
      .. msg(o.missing)
      .. "."
  end
  res.need = o.build and o.need or { [o.item] = o.count }
  res.missing = o.missing
  return o, res
end

local function idle(a)
  return not a.task and #a.tasks == 0
end
local function follow(a, s)
  if s.follow and idle(a) then
    A.enqueue("main", { kind = "follow", player = s.owner, auto = true, mate_follow = true, ticks = 18000 })
  end
end
local function interrupt_follow(a)
  local t = a.task or a.tasks[1]
  if t and t.kind == "follow" and #a.tasks <= (a.task and 0 or 1) then
    A.clear("main")
  end
end
local function cancel_craft(c)
  if c and c.crafting_queue_size > 0 then
    local q = c.crafting_queue
    if q and q[1] then
      c.cancel_crafting({ index = 1, count = q[1].count })
    end
  end
end

function M.stop(p)
  local s, a = state(), storage.agents.main
  if s and s.owner ~= p.index then
    return "This engineer belongs to another player."
  end
  if s and s.order and s.order.job then
    B.cancel(s.order.job)
  end
  if a then
    if a.task and a.task.mate and a.task.kind == "craft" then
      cancel_craft(live())
    end
    B.cancel_for_agent("main")
    A.clear("main")
    a.mate_error = nil
  end
  storage.companion_work = nil
  return "Stopped. Existing buildings and any ghosts already placed remain."
end

function M.give(p, item, n)
  local s, c = state(), live()
  if not c or not s or s.owner ~= p.index then
    return "Ask me to join you first."
  end
  local sent = {}
  if item then
    if not integer(n, 1, 500) or not S.simple(item) then
      return "Use give ITEM COUNT with a regular material."
    end
    sent[item] = S.handover(p, c, item, n)
  else
    local o = s.order
    if not o or o.stage ~= "waiting" or o.bots then
      return "No personal handoff needed right now."
    end
    -- Prefer complete parts over their ingredients. Recompute before taking raw items.
    for _, field in ipairs({ "direct", "missing" }) do
      local plan = S.plan(p, c, o)
      if field == "missing" or o.build then
        for name, count in pairs(plan[field]) do
          local moved = S.handover(p, c, name, count)
          if moved > 0 then
            sent[name] = (sent[name] or 0) + moved
          end
        end
      end
    end
  end
  local list = S.list(sent)
  if list == "" then
    return "Come within reach with the requested normal-quality items and check backpack space."
  end
  if s.order then
    s.order.retry = 0
  end
  return "Received " .. list .. "."
end

function M.begin(h, p, o)
  if o.action == "stop" then
    return M.stop(p)
  end
  local s = state() or { owner = p.index, follow = true }
  if s.owner ~= p.index or (s.order and s.order.stage ~= "waiting") then
    return "Busy. Stop the current job first."
  end
  if s.order and s.order ~= o.previous then
    return "The job changed. Please ask again."
  end
  if not live() then
    h.spawn_ai_engineer({
      id = "main",
      surface = p.surface.name,
      position = p.position,
      name = "Engineer",
      no_starter_kit = true,
    })
  end
  local c, a = live(), storage.agents.main
  if not c or c.surface ~= p.surface or c.force ~= p.force then
    return "I cannot join you here."
  end
  interrupt_follow(a)
  if not idle(a) then
    return "Already busy. Stop the current job first."
  end
  a.companion, a.no_starter_kit, a.mate_error = true, true, nil
  storage.companion_work = s
  if not o.need then
    s.follow = true
    follow(a, s)
    return "I'll follow you."
  end
  o.parent, o.previous = s.order, nil
  s.order = o
  o.stage = "preparing"
  return "Starting " .. o.action .. "."
end

local function finish(a, s, text, say)
  if s.order.blocked then
    B.cancel(s.order.blocked)
  end
  local parent = s.order.parent
  s.order = parent
  if parent then
    parent.retry = 0
    text = text .. " Resuming the previous order."
  else
    follow(a, s)
  end
  say(text)
end
local function advance(h, p, s, a, c, say)
  local o = s.order
  if not o then
    return follow(a, s)
  end
  if o.job then
    local job = B.get_job(o.job)
    if job and job.state == "running" then
      return
    end
    if job and job.state == "blocked" and next(job.missing) then
      -- Reuse the same partially built job, so already placed parts are not charged twice.
      o.blocked, o.job, o.stage, o.need = o.job, nil, "preparing", B.pending_needs(job)
      return
    end
    if not job or job.state ~= "done" then
      return finish(a, s, "Construction stopped. Check the site, access and inventory.", say)
    end
    local report = o.bots and "Blueprint placed. Robots handle construction."
      or "Finished building " .. o.action .. "."
    if o.action == "line" then
      report = report .. " Supply the west chests and connect power. Collect " .. o.item .. " on the east."
      if not o.bots then
        storage.companion_outputs = storage.companion_outputs or {}
        local origin = o.build.entities[1]
        for i = 0, o.count - 1 do
          local box = p.surface.find_entity("iron-chest", { origin.x + 6, origin.y + i * 4 })
          if box and box.force == p.force then
            storage.companion_outputs[box.unit_number] = box
          end
        end
      end
    end
    return finish(a, s, report, say)
  end
  if a.mate_error then
    local reason = a.mate_error
    a.mate_error = nil
    return finish(a, s, "Work stopped. " .. reason .. ".", say)
  end
  local plan
  if o.stage == "waiting" then
    if o.retry > game.tick then
      return
    end
    plan = S.plan(p, c, o)
    if not next(plan.pickup) and next(plan.missing) and msg(plan.missing) == o.notice then
      o.retry = game.tick + 300
      follow(a, s)
      return
    end
    interrupt_follow(a)
  end
  if not idle(a) or c.crafting_queue_size > 0 then
    return
  end
  if o.stage == "delivering" then
    return finish(a, s, "Delivered " .. (a.mate_delivered or 0) .. " " .. o.item .. ".", say)
  end
  if o.bots then
    local gap = coverage(p, o)
    if not gap then
      return finish(a, s, "No construction robots cover this whole site.", say)
    end
    if next(gap) then
      say("Robot network still needs " .. msg(gap) .. ".")
    end
  else
    plan = plan or S.plan(p, c, o)
    local item = util.sorted_keys(plan.pickup)[1]
    if item then
      if o.stage ~= "collecting" then
        say("Collecting " .. msg(plan.pickup) .. ".")
      end
      o.stage = "collecting"
      A.enqueue("main", {
        kind = "mate_pickup",
        mate = true,
        item = item,
        target = held(c, item) + plan.pickup[item],
        source = o.source,
        center = o.center,
        radius = o.radius,
        skip = {},
        deadline = game.tick + 3600,
      })
      return
    end
    if next(plan.missing) then
      local need = msg(plan.missing)
      if o.notice ~= need then
        say(
          "I still need "
            .. need
            .. ". I'll keep checking. Hand them over with Give missing or type give ITEM COUNT."
        )
      end
      o.stage, o.retry, o.notice, o.missing = "waiting", game.tick + 300, need, plan.missing
      follow(a, s)
      return
    end
    local task = plan.crafts[1]
    if task then
      if o.stage ~= "crafting" then
        say("Crafting the parts.")
      end
      o.stage, task.kind, task.mate = "crafting", "craft", true
      A.enqueue("main", task)
      return
    end
  end
  if o.destination then
    o.stage, a.mate_delivered = "delivering", nil
    A.enqueue("main", {
      kind = "mate_delivery",
      mate = true,
      destination = o.destination,
      action = o.action,
      item = o.item,
      count = o.count,
      deadline = game.tick + 3600,
    })
    return
  end
  if not o.build then
    return finish(a, s, "Done. Carrying " .. held(c, o.item) .. " " .. o.item .. ".", say)
  end
  if o.action == "line" and not S.recipe(p.force, o.item, "assembling-machine-1") then
    return finish(a, s, "The recipe is no longer available.", say)
  end
  if o.blocked then
    local prev = B.get_job(o.blocked)
    if not prev or prev.state ~= "blocked" then
      return finish(a, s, "Construction interrupted.", say)
    end
    h.job_resume({ id = o.blocked })
    o.stage, o.job, o.blocked = "building", o.blocked, nil
    return say("Resuming construction.")
  end
  local res = inspect(h, p, o, o.build.entities)
  if res.error then
    return finish(a, s, "The site or research changed. Please choose another placement.", say)
  end
  local result = h.build(o.build)
  if not result.accepted then
    return finish(a, s, "Placement rejected. Check the site.", say)
  end
  o.stage, o.job = "building", result.job
  B.get_job(o.job).teammate = true
  say(o.bots and "Sending the blueprint to construction robots." or "Walking to the site and building by hand.")
end

function M.tick(h, p, say)
  local s, c = state(), live()
  if not s or p.index ~= s.owner or not c or c.surface ~= p.surface or c.force ~= p.force then
    return
  end
  local ok, err = pcall(advance, h, p, s, storage.agents.main, c, say)
  if not ok then
    log("[Engineer] " .. tostring(err))
    M.stop(p)
    say("Stopped after a work error. Check factorio-current.log.")
  end
end

function M.status()
  local s, c = state(), live()
  if not c then
    return "Off duty"
  end
  if not s then
    return "Idle"
  end
  if not s.order then
    return s.follow and "Following" or "Idle"
  end
  return s.order.action .. " / " .. s.order.stage
end
function M.supplies(p, items)
  return S.supplies(p, live(), items)
end
function M.snapshot()
  local st = state()
  local o = st and st.order
  return {
    available = live() ~= nil,
    action = o and o.action,
    stage = o and o.stage,
    missing = o and o.stage == "waiting" and o.missing,
  }
end
return M
