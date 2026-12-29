-- Progress is measured within the named step. Walking time, belt transit and
-- other players' inventories make a whole-project ETA unreliable.
local S = require("modules.materials")
local B = require("modules.builder")
local util = require("modules.util")
local P = {}
local labels = {
  fortify = "Fortify",
  rail = "Build railway",
  freight = "Ore shuttle",
  schedule = "Schedule train",
  line = "Build a line",
  row = "Build a row",
  optimize = "Optimize production",
  redesign = "Redesign production",
  circuit = "Rewire circuit",
  set_recipe = "Set recipe",
  solar = "Build solar field",
  steam = "Build steam power",
  ["iron-plate"] = "Smelt iron",
  ["copper-plate"] = "Smelt copper",
  refuel = "Refuel",
  supply = "Supply",
  fetch = "Fetch",
  collect = "Collect",
  belt = "Pick up from belts",
  craft = "Handcraft",
  hand = "Give from backpack",
  bring = "Bring to player",
  spawn = "Join",
  follow = "Follow",
  stop = "Stop",
}
local function title(o)
  local name = labels[o.action] or o.action
  if o.destination and o.item == "coal" and o.action == "optimize" then
    name = "Refuel boiler"
  end
  return name .. (o.item and "   /   " .. o.item or "")
end
-- Name the current trip, which may be a supply run for a different order.
-- Only show known prototype names and counts. Keep user text out of map labels.
local function action(verb, item, count)
  local name = item and item:gsub("-", " ") or ""
  return verb .. (count and count > 0 and (" " .. count .. " ×") or "") .. (name ~= "" and " " .. name or "")
end

function P.destination(a, o)
  local t = a.task
  if t.kind == "follow" then
    return t.rendezvous and "Meet you" or "Follow you"
  elseif t.kind == "mate_pickup" then
    local left = t.target - S.amount(a.entity.get_main_inventory(), t.item)
    return action("Pick up", t.item, left)
  elseif t.kind == "mate_delivery" then
    return action(t.action == "refuel" and "Refuel with" or "Deliver", t.item, t.count)
  elseif t.kind == "mate_manufacture" then
    return action((t.dispatched or o and o.stage == "collecting") and "Collect" or "Make", t.recipe)
  elseif t.kind == "build" then
    if t.away then
      return "Make room to build"
    end
    if t.clear and #t.clear > 0 then
      return "Clear approved site"
    end
    local job = B.get_job(t.job)
    local entity = job and job.entities[t.idx]
    return action("Build", entity and entity.name)
  elseif t.kind ~= "goto" then
    return action(labels[t.kind] or "Work here", type(t.item) == "string" and t.item or nil)
  end
  if not o then
    return "Walk here"
  end
  if o.recovery then
    return o.stage == "carrying" and "Return recovered items" or "Recover items"
  end
  if o.gift and o.stage == "carrying" then
    return action("Give you", o.item, o.count - (o.delivered or 0))
  end
  if o.stage == "returning_parts" then
    return "Bring parts  ·  " .. (labels[o.action] or "Construction site")
  end
  if o.project and o.target then
    return action(
      o.quality_source and "Pick up" or o.project.direct and "Build" or "Complete ghost",
      o.target.name
    )
  end
  if o.recipe_change then
    return action("Set recipe", o.recipe_change.recipe)
  end
  if o.circuit then
    return "Wire circuit"
  end
  if o.beacons then
    local row = o.beacons[o.next_beacon or 1]
    return action("Install", o.item, row and row.count)
  end
  if o.bench then
    if o.stage == "deploying" then
      return "Set up workshop"
    end
    if o.stage == "packing_kit" then
      return "Pack workshop"
    end
    return action("Make", o.bench.recipe)
  end
  local w = o.works or o.robot
  if w then
    local row = w.rows and w.rows[w.index]
    if row and o.stage == "constructing" then
      return action("Build", row.name)
    end
    if w.load then
      return "Load robots"
    end
    if w.edit then
      return action("Set request for", w.edit.item, w.edit.count)
    end
    if w.tune then
      return "Adjust robot limits"
    end
    if o.robot then
      return "Check robot network"
    end
  end
  local job = labels[o.action] or "Visit worksite"
  return o.item and action(job .. "  · ", o.item) or job
end

local function steps(o)
  if o.works then
    return { "Gather", "Build", "Check service" }
  end
  if o.refit then
    return { "Gather", "Position", "Dismantle and rebuild", "Verify production" }
  end
  if not o.need then
    return { "Join" }
  end
  if o.bots then
    if o.line then
      return { "Send blueprint", "Robot construction", "Verify production" }
    end
    return { "Send blueprint" }
  end
  local list = { "Gather" }
  if o.fabricate then
    list[#list + 1] = "Make parts"
  end
  if o.build then
    list[#list + 1] = "Build"
    if o.line then
      list[#list + 1] = "Verify production"
    end
  elseif o.destination then
    list[#list + 1] = "Deliver"
  elseif o.action == "craft" then
    list[#list + 1] = "Handcraft"
  end
  return list
end
local function at(pos)
  return pos and (" at (%g, %g)"):format(pos.x, pos.y) or ""
end
local function count(r, n, total, label)
  if not total or total <= 0 then
    return
  end
  n = math.min(total, math.max(0, n))
  r.ratio = n / total
  r.detail = ("%d / %d %s"):format(n, total, label)
end

function P.describe(o, c, a, pending)
  local list = steps(o)
  local journey = 0
  if o.departure then
    table.insert(list, 1, "Travel")
    if not o.bots then
      table.insert(list, 1, "Pack")
    end
    journey = o.bots and 1 or 2
  end
  local r = { title = title(o), path = table.concat(list, "  >  "), detail = "" }
  if pending then
    r.phase = "Awaiting approval"
    r.detail = o.build and (#o.build.entities .. " planned placements") or "Ready for review"
    if next(o.missing or {}) then
      r.detail = "Missing  " .. S.list(o.missing)
    end
    if o.refit then
      r.detail = ("%d removal(s)   /   %.3g to %.3g/s estimated   "):format(
        #o.refit.old,
        o.refit.before,
        o.refit.after
      ) .. r.detail
    end
    if o.departure then
      r.detail = ("%d tiles to (%g, %g)   /   "):format(o.distance, o.center.x, o.center.y) .. r.detail
    end
    return r
  end
  if o.sections then
    r.title = r.title .. ("   /   Section %d of %d"):format(o.index, #o.sections)
  end
  if o.started_at then
    local sec = math.max(0, math.floor((game.tick - o.started_at) / 60))
    r.elapsed = ("%dm %02ds"):format(math.floor(sec / 60), sec % 60)
  end
  local t = a and (a.task or a.tasks[1]) or {}
  local stage = o.stage
  local step = journey + 1
  if o.departure and not o.arrived then
    step = 1
  end
  local inv = c and c.get_main_inventory()
  if stage == "searching" then
    r.detail = "Checking chests, production and belts across this surface"
  elseif stage == "returning_parts" then
    r.detail = ("Returning to (%g, %g) with parts   /   %d tiles away"):format(
      o.center.x,
      o.center.y,
      math.ceil(util.dist(c.position, o.center))
    )
  elseif stage == "traveling" then
    step = journey
    local left = math.ceil(util.dist(c.position, o.center))
    r.ratio = math.min(1, math.max(0, 1 - left / math.max(1, o.travel_start)))
    r.detail = ("Walking to (%g, %g)   /   %d tiles away"):format(o.center.x, o.center.y, left)
  elseif stage == "packing" and t.kind ~= "mate_pickup" then
    r.detail = ("Checking parts before walking to (%g, %g)"):format(o.center.x, o.center.y)
  elseif stage == "waiting" then
    r.blocked = true
    r.detail = o.locked and "Waiting for research  " .. o.locked
      or (not next(o.missing or {}) and o.notice or "Need  " .. S.list(o.missing or {}))
        .. "    /    Checking every 5s"
  elseif (stage == "packing" or stage == "collecting") and t.kind == "mate_pickup" then
    local start = t.initial or 0
    local target = t.site and t.site.valid and t.site.position
    count(r, S.amount(inv, t.item) - start, t.target - start, t.item .. at(target))
    if target then
      r.detail = r.detail .. ("    /    %d tiles away"):format(math.ceil(util.dist(c.position, target)))
    end
  elseif stage == "monitoring" then
    step = journey + 2
    r.detail = ("Measuring baseline for %.0f seconds"):format(o.window / 60)
    r.ratio = math.min(1, (game.tick - (o.measure_start or o.started_at)) / o.window)
  elseif stage == "positioning" then
    step = journey + 2
    r.detail = "Walking into reach of all approved machines"
  elseif stage == "changeover" then
    step = journey + 3
    r.ratio = math.min(1, (game.tick - o.change_start) / math.max(1, o.change_ticks))
    r.detail = ("Preparing to replace %d machine(s) at (%g, %g)"):format(#o.refit.old, o.center.x, o.center.y)
  elseif stage == "verifying" then
    step = #list
    count(r, o.verified or 0, #o.rebuilt, "machines produced a fresh batch")
  elseif stage == "workshop" or stage == "building" then
    step = stage == "workshop" and journey + 2 or o.bots and journey + 1 or #list - (o.line and 1 or 0)
    local job = B.get_job(o.job)
    if job then
      local active = t.idx and job.entities[t.idx]
      local label = o.bots and "blueprint placements" or stage == "workshop" and "parts assembler" or "placed"
      if active then
        label = label .. "    /    " .. active.name .. at(active.pos)
      end
      count(r, job.placed or 0, #job.entities, label)
    end
  elseif stage == "manufacturing" then
    step = journey + 2
    local site = o.station and o.station.valid and o.station.position
    if t.batch and t.loaded then
      count(r, t.batch - t.loaded, t.batch, (t.recipe or o.last_recipe) .. " in this batch" .. at(site))
    else
      r.detail = "Loading " .. o.last_recipe .. at(site)
    end
  elseif stage == "crafting" then
    step = #list
    local queue = c and c.crafting_queue
    if t.count and queue and queue[1] then
      count(r, t.count - queue[1].count, t.count, t.recipe .. " crafts")
    end
  elseif stage == "delivering" then
    step = #list
    r.detail = "Carrying " .. o.count .. " " .. o.item .. at(o.destination.valid and o.destination.position)
  elseif stage == "testing" then
    step = #list
    local total = #o.build.entities
    if o.bots and (o.actual_placed or 0) < total then
      step = journey + 2
      count(r, o.actual_placed or 0, total, "built by robots")
    else
      count(r, o.verified or 0, #o.line.machines, "machines produced a batch")
    end
    if o.check_issue then
      r.detail = r.detail .. "    /    " .. o.check_issue
    end
  elseif o.need and not o.bots then
    local have, total = 0, 0
    for item, n in pairs(o.need) do
      total = total + n
      have = have + math.min(n, S.amount(inv, item))
    end
    count(r, have, total, "required items in backpack")
  end
  r.phase = ("Step %d of %d    %s"):format(
    step,
    #list,
    o.locked and "Waiting for research" or r.blocked and "Waiting for supplies" or list[step]
  )
  if stage == "workshop" then
    r.phase = r.phase .. "    /    Build workshop"
  end
  r.path = list[step + 1] and "Next    " .. table.concat(list, "  >  ", step + 1) or "Final step"
  if o.parent then
    r.path = "Resume afterwards    " .. title(o.parent)
  end
  if o.recipe_change then
    r.phase = "Set " .. o.recipe_change.recipe .. at(o.center)
  end
  if o.circuit then
    r.phase = ("Inspect devices %d/%d before wiring"):format(o.circuit.index, #o.circuit)
    r.ratio = (o.circuit.index - 1) / #o.circuit
  end
  if o.project then
    local q = o.project
    r.title = (q.direct and "Direct build   /   %d of %d built" or "Shared blueprint   /   %d of %d built"):format(
      q.built,
      q.total - (q.omitted or 0)
    )
    r.phase = stage == "waiting" and "Waiting for supplies"
      or stage == "assisting" and "Waiting for access or robots"
      or stage == "positioning" and (q.direct and "Walking to site" or "Walking to ghost")
      or stage == "assembling" and "Building together"
      or stage
    r.path = o.target and (o.target.name .. at(o.target.pos))
      or (q.direct and "Checking remaining parts" or "Checking remaining ghosts")
    r.ratio = q.built / math.max(1, q.total - (q.omitted or 0))
    if q.service and (q.service.plan or stage == "turret_check") then
      local s = q.service
      r.title = ("Turret supply   /   %d of %d checked"):format(s.index - 1, #s.targets)
      if stage == "turret_check" then
        r.phase = "Checking power and fuel"
      end
      if s.detail then
        r.path = s.detail
      end
      r.ratio = (s.index - 1 + (s.plan and (s.next - s.first) / math.max(1, q.total - s.first + 1) or 0))
        / #s.targets
    end
  end
  if o.recovery then
    r.title = "Recover belongings"
    r.phase = stage == "carrying" and "Bringing items back"
      or stage == "handoff" and "Free backpack slots"
      or "Walking to the body"
    r.detail = ("Carrying %d stacks"):format(#o.cargo)
    r.path = "Return items to you"
  end
  if o.action == "craft" and not o.requests and inv then
    local left = math.max(0, math.min(o.count, o.need[o.item] - S.amount(inv, o.item)))
    r.title = ("Craft   /   %s   /   %d of %d"):format(o.item, o.count - left, o.count)
  end
  if o.requests then
    r.title = ("Craft together   /   %d requests"):format(#o.requests)
    r.path = o.replan and "Rechecking common ingredients after the current batch"
      or "Targets    " .. S.list(o.need)
  end
  if o.gift and (stage == "handoff" or stage == "carrying") then
    r.phase = stage == "carrying" and "Bringing items to you" or "Waiting for backpack space"
    count(r, o.delivered or 0, o.count, "transferred")
    r.path = "Hand to you"
  end
  if o.works and o.works.started then
    local w = o.works
    local row = w.rows[w.index]
    r.phase = w.phase or "Walking to train"
    r.path = row and row.name .. at(row.position) or "Check schedule"
    count(r, w.index - 1, math.max(1, #w.rows), "placements")
    if w.dispatched then
      r.phase = "Checking first shipment"
      r.path = w.arrived and "Unloading"
        or w.loaded and "Return to depot"
        or w.reached and "Loading ore"
        or "Travel to mine"
    end
  end
  if o.robot then
    local w = o.robot
    r.title = "Robot network   /   " .. w.op
    if w.started then
      local row = w.rows[w.index]
      r.phase = row and "Build network"
        or o.stage == "verifying" and "Check power and coverage"
        or "Configure logistics"
      if row then
        r.path = row.name .. at(row.position)
      end
      count(r, w.index - 1, #w.rows, "placements")
    end
  end
  if o.beacons and o.stage == "installing" then
    r.phase = "Loading beacons"
    count(r, (o.next_beacon or 1) - 1, #o.beacons, "beacons")
    r.path = "Use reviewed empty slots"
  end
  if o.bench then
    local bench = o.bench
    r.phase = stage == "deploying" and "Setting up workshop"
      or stage == "packing_kit" and "Packing machines and modules"
      or ("Portable workshop (%d)"):format(bench.kit.size or 3)
    count(r, bench.completed, bench.units * bench.yield, bench.recipe)
    r.path = "Portable workshop    " .. S.list(bench.kit.goals)
  end
  if t.rendezvous then
    r.phase = "Coming to you"
    r.path = c and c.crafting_queue_size > 0 and "Handcrafting on the way" or "Resume current work"
  end
  if a and a.ride then
    r.phase = "Riding the train"
    r.detail = a.ride.to.valid and ("Getting off" .. at(a.ride.to.position)) or "Waiting for a safe stop"
  elseif t.rail then
    r.phase = t.rail.wait and "Waiting for a train" or "Walking to the station"
  end
  return r
end
return P
