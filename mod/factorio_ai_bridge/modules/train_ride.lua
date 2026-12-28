-- Take a vacant seat on a scheduled service. No writes to the train,
-- its cargo, station names, schedule, manual mode or speed.
local util = require("modules.util")
local R = {}
local function safe(train)
  if not train or not train.valid or train.manual_mode then
    return
  end
  local schedule = train.schedule
  if not schedule or not schedule.records or #schedule.records < 2 then
    return
  end
  for _, record in ipairs(schedule.records) do
    if record.temporary or record.created_by_interrupt then
      return
    end
    for _, cond in ipairs(record.wait_conditions or {}) do
      if cond.type:find("passenger", 1, true) then
        return
      end
    end
  end
  return schedule
end
local function choose(c, goal)
  local distance = util.dist(c.position, goal)
  if distance < 120 then
    return
  end
  local stops = c.surface.find_entities_filtered({ type = "train-stop", force = c.force })
  local names = {}
  for _, s in ipairs(stops) do
    -- A shared destination name can route to the wrong end of a factory.
    if names[s.backer_name] ~= nil then
      names[s.backer_name] = false
    else
      names[s.backer_name] = s
    end
  end
  local best, cost
  for _, s in ipairs(stops) do
    local start = util.dist(c.position, s.position)
    if start < distance * 0.4 and not s.to_be_deconstructed() then
      for _, train in pairs(s.get_train_stop_trains()) do
        local plan = safe(train)
        if plan then
          for i, r in ipairs(plan.records) do
            if r.station == s.backer_name then
              local stop = names[plan.records[i % #plan.records + 1].station]
              if stop and stop ~= s and not stop.to_be_deconstructed() then
                local walk = start + util.dist(goal, stop.position)
                local score = walk + util.dist(s.position, stop.position) * 0.28 + (train.station == s and 0 or 38)
                if score < distance - 45 and (not best or score < cost) then
                  best, cost =
                    {
                      from = s,
                      to = stop,
                      goal = goal,
                      budget = math.min(1800, math.ceil((distance - score) * 4)),
                    }, score
                end
              end
            end
          end
        end
      end
    end
  end
  return best
end
local function seat(train, c, stop)
  local plan = safe(train)
  if
    not plan
    or train.speed ~= 0
    or plan.records[plan.current % #plan.records + 1].station ~= stop.backer_name
  then
    return
  end
  local best, dist
  for _, v in ipairs(train.carriages) do
    if (v.type == "cargo-wagon" or v.type == "locomotive") and v.force == c.force and not v.get_driver() then
      local d = util.dist(c.position, v.position) + (v.type == "locomotive" and 8 or 0)
      if not best or d < dist then
        best, dist = v, d
      end
    end
  end
  return best
end
local function walk_to(a, t, target, radius, walk, reset)
  if not a.goal or util.dist(a.goal, target) > 1 then
    reset(a)
    t.walking = nil
  end
  return walk(a, t, target, radius)
end
function R.go(a, t, goal, radius, walk, reset)
  local c = a.entity
  if not t.rail_goal or util.dist(goal, t.rail_goal) > 64 then
    t.rail_goal = { x = goal.x, y = goal.y }
    t.rail = choose(c, goal)
  end
  local route = t.rail
  if not route then
    return walk(a, t, goal, radius)
  end
  local src, dst = route.from, route.to
  if src.valid and dst.valid and src.force == c.force and dst.force == c.force and not c.vehicle then
    local at = util.dist(c.position, src.position)
    if at > 5 and not route.wait then
      a.state = "TO_STATION"
      if walk_to(a, t, src.position, 4, walk, reset) ~= "failed" then
        return "walking"
      end
    else
      route.wait = route.wait or game.tick
      if game.tick - route.wait < route.budget then
        local train = src.get_stopped_train()
        local v = seat(train, c, dst)
        if not v then
          a.state = "AT_STATION"
          c.walking_state = { walking = false, direction = defines.direction.north }
          return "walking"
        end
        if util.dist(c.position, v.position) > 5 then
          if walk_to(a, t, v.position, 4, walk, reset) ~= "failed" then
            return "walking"
          end
        else
          c.walking_state = { walking = false, direction = defines.direction.north }
          v.set_driver(c)
          if v.get_driver() == c then
            a.ride = { from = src, to = dst, vehicle = v, since = game.tick }
            a.state = "RIDING"
            reset(a)
            t.rail, t.walking = nil, nil
            return "walking"
          end
        end
      end
    end
  end
  -- A missed train never cancels the job. Continue on foot.
  reset(a)
  t.rail, t.walking = nil, nil
  return walk(a, t, goal, radius)
end
function R.tick(a)
  local r = a.ride
  local v = r.vehicle
  if v.valid and v.get_driver() == a.entity then
    local train = v.train
    if train and train.valid then
      if train.speed ~= 0 then
        r.left = true
        r.last_move = game.tick
        return true
      end
      local station = train.station
      if
        not r.cancel
        and not train.manual_mode
        and r.to.valid
        and (not station or (station == r.from and not r.left))
        and game.tick - (r.last_move or r.since) < 1800
      then
        return true
      end
    end
    -- Exit only at rest. This also handles changed routes and Stop.
    v.set_driver(nil)
    if v.valid and v.get_driver() == a.entity then
      return true
    end
  end
  a.ride = nil
  a.state = "IDLE"
  if a.task then
    a.task.walking = nil
  end
  return false
end
return R
