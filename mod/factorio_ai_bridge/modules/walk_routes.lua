-- Recovery for a walking companion. Keep the original task and goal through
-- every temporary leg. Neither the gateway nor a pathfinder flag can mine.
local util = require("modules.util")
local Scanner = require("modules.scanner")
local M = {}
-- The deconstruction "rock" filter also matches ruins and some alien remains.
local rocks = {
  ["big-rock"] = true,
  ["huge-rock"] = true,
  ["big-sand-rock"] = true,
  ["big-volcanic-rock"] = true,
  ["huge-volcanic-rock"] = true,
  ["big-volcanic-rock-hot"] = true,
  ["huge-volcanic-rock-hot"] = true,
}
local function natural(c, e, zones)
  if
    not (e and e.valid and e.surface == c.surface and e.force.name == "neutral" and e.minable)
    or (e.type ~= "tree" and not (e.type == "simple-entity" and rocks[e.name]))
    or e.last_user
    or not e.prototype.mineable_properties.minable
  then
    return false
  end
  local box = e.bounding_box
  for _, z in ipairs(zones) do
    local b = z.box
    if
      box.left_top.x <= b[3]
      and box.left_top.y <= b[4]
      and box.right_bottom.x >= b[1]
      and box.right_bottom.y >= b[2]
    then
      return false
    end
  end
  return true
end

-- Inspect the footprint of one blocked half-step. Reject ambiguous collisions,
-- water, buildings, crops and protected trees even if the engine suggests breaking through.
local function obstacle(c, q, zones, corridor)
  local mask = c.prototype.collision_mask.layers
  local box = util.entity_box(c.prototype, q, defines.direction.north)
  local target
  for _, e in pairs(c.surface.find_entities_filtered({ area = box, collision_mask = mask })) do
    if e ~= c then
      if (target and not corridor) or not natural(c, e, zones) then
        return
      end
      target = e
    end
  end
  if target and c.surface.count_tiles_filtered({ area = box, collision_mask = mask, limit = 1 }) == 0 then
    return target
  end
end

local function protected(c)
  return Scanner.read_map_tags({ surface = c.surface.name }, c.force).no_ai
end

local function reset_motion(a)
  local p = a.entity.position
  a.stuck = { x = p.x, y = p.y, tick = game.tick, count = 0 }
  a.best_d, a.best_tick = util.dist(p, a.goal), game.tick
end

local function stop(a)
  a.entity.walking_state = { walking = false, direction = defines.direction.north }
end

local function cancel_request(a)
  if a.path_req then
    storage.path_requests[a.path_req] = nil
  end
  a.path_req, a.path_req_tick, a.path_retry_tick, a.direct, a.path, a.path_i = nil, nil, nil, nil, nil, nil
end

function M.request(a, fine)
  cancel_request(a)
  stop(a)
  local c = a.entity
  a.state, a.obstacle = "WALKING", nil
  local r = a.route or { detours = 0 }
  a.route = r
  r.fine, r.leg, r.offer, r.search = fine, nil, nil, nil
  a.path_req = c.surface.request_path({
    bounding_box = c.prototype.collision_box,
    collision_mask = c.prototype.collision_mask,
    start = c.position,
    goal = a.goal,
    force = c.force,
    entity_to_ignore = c,
    radius = math.max(0.5, a.goal_r - 0.5),
    can_open_gates = true,
    pathfind_flags = {
      cache = false,
      prefer_straight_paths = not fine,
      allow_destroy_friendly_entities = false,
      allow_paths_through_own_entities = false,
    },
    path_resolution_modifier = fine and 1 or 0,
  })
  a.path_req_tick = game.tick
  storage.path_requests[a.path_req] = a.id
end

function M.blocked(a)
  local r = a.route
  cancel_request(a)
  stop(a)
  r.leg, r.offer = nil, nil
  if not r.fine then
    M.request(a, true)
  else
    r.search = true
  end
end

function M.finished(a, e)
  local r = a.route
  if e.try_again_later then
    a.path_retry_tick = game.tick + 30
    return
  end
  if not e.path or #e.path == 0 then
    return M.blocked(a)
  end
  local points = {}
  for i, wp in ipairs(e.path) do
    if wp.needs_destroy_to_reach and not r.fine then
      return M.blocked(a)
    end
    points[i] = wp.position
  end
  a.path, a.path_i = points, 1
  reset_motion(a)
end

local directions = { { 1, 0 }, { 0, 1 }, { -1, 0 }, { 0, -1 } }
local function location(p, dx, dy)
  return { x = p.x + dx * 0.5, y = p.y + dy * 0.5 }
end
-- Flood only the nearby walkable ground on a stall (at most 25 x 25 cells).
-- Retain paths to distinct exits and the first natural obstruction on each edge.
local function alternatives(a, allow_clear)
  local c, r = a.entity, a.route
  local s, p = c.surface, c.position
  local zones = allow_clear and not game.is_multiplayer() and protected(c)
  local start = { point = p, x = 0, y = 0, steps = 0 }
  local queue, seen, edges, open = { start }, { [0] = start }, {}, {}
  local head = 1
  while head <= #queue do
    local node = queue[head]
    head = head + 1
    for i, d in ipairs(directions) do
      local x, y = node.x + d[1], node.y + d[2]
      local key = x * 64 + y
      if math.abs(x) <= 12 and math.abs(y) <= 12 and not seen[key] then
        local q = location(p, x, y)
        if not s.entity_prototype_collides(c.name, q, false) then
          local t = { x = x, y = y, point = q, prev = node, steps = node.steps + 1 }
          seen[key] = t
          queue[#queue + 1] = t
          if math.max(math.abs(x), math.abs(y)) >= 6 then
            local side = math.abs(x) >= math.abs(y) and (x > 0 and 1 or 3) or (y > 0 and 2 or 4)
            local score = util.dist(q, a.goal) + t.steps * 0.08
            if (not r.last or util.dist(q, r.last) > 3) and (not open[side] or score < open[side].score) then
              open[side] = { node = t, score = score, point = q }
            end
          end
        elseif zones then
          local e = obstacle(c, q, zones)
          if e then
            edges[#edges + 1] =
              { node = node, hit = q, target = e, original = e.position, direction = i, x = x, y = y }
          end
        end
      end
    end
  end
  local choices = {}
  if not allow_clear or r.detours < 2 then
    for i = 1, 4 do
      if open[i] then
        choices[#choices + 1] = open[i]
      end
    end
  end
  -- A sideways move is cheaper than mining. If a clean way around the
  -- obstacle exists in the flood, do not cut it even on a later attempt.
  if #choices == 0 then
    for _, edge in ipairs(edges) do
      local d = directions[edge.direction]
      -- A tight cluster may take several digs. Check the corridor through it,
      -- but only ever mine the first blocker before searching again.
      local previous, extra = edge.target, 0
      for n = 1, 12 do
        local x, y = edge.x + d[1] * n, edge.y + d[2] * n
        local beyond = location(p, x, y)
        if not s.entity_prototype_collides(c.name, beyond, false) then
          if not seen[x * 64 + y] and util.dist(beyond, a.goal) < util.dist(edge.node.point, a.goal) then
            edge.point = beyond
            edge.score = util.dist(beyond, a.goal) + (edge.node.steps + n) * 0.25 + extra * 6
            choices[#choices + 1] = edge
          end
          break
        end
        local next_blocker = obstacle(c, beyond, zones, true)
        if not next_blocker then
          break
        end
        if next_blocker ~= previous then
          previous, extra = next_blocker, extra + 1
        end
      end
    end
  end
  table.sort(choices, function(l, h)
    return l.score < h.score
  end)
  return choices
end

local function start_leg(a, leg)
  local r = a.route
  cancel_request(a)
  stop(a)
  r.leg, r.offer, r.search = leg, nil, nil
  r.last = a.entity.position
  r.detours = r.detours + 1
  local points, node = {}, leg.node
  while node.prev do
    table.insert(points, 1, node.point)
    node = node.prev
  end
  leg.node = nil
  a.path, a.path_i = points, 1
  reset_motion(a)
end

local function offer(a, choices, automatic)
  storage.route_serial = (storage.route_serial or 0) + 1
  a.route.offer = {
    id = storage.route_serial,
    choices = choices,
    origin = a.entity.position,
    automatic = automatic,
    expires = game.tick + (automatic and 90 or 1800),
  }
end
local function current(p)
  local a = storage.agents and storage.agents.main
  local c = a and a.companion and a.entity
  if
    c
    and c.valid
    and c.surface == p.surface
    and c.force == p.force
    and not c.vehicle
    and a.task
    and a.goal
    and a.route
  then
    return a
  end
end
function M.status(p, inspect)
  local a = current(p)
  if not a then
    local main = storage.agents and storage.agents.main
    local c = main and main.companion and main.entity
    if c and c.valid and c.surface == p.surface and c.force == p.force then
      return { walking = false, x = c.position.x, y = c.position.y }
    end
    return { walking = false }
  end
  local c, r = a.entity, a.route
  local result = {
    walking = true,
    x = c.position.x,
    y = c.position.y,
    goal_x = a.goal.x,
    goal_y = a.goal.y,
    detours = r.detours,
  }
  if a.obstacle then
    result.clearing = true
    return result
  end
  if inspect and not r.search and not (r.offer and r.offer.automatic) then
    offer(a, alternatives(a, false), false)
  end
  local o = r.offer
  if o and game.tick < o.expires then
    result.id, result.options = o.id, {}
    for i, v in ipairs(o.choices) do
      result.options[i] = { choice = i, x = v.point.x, y = v.point.y, steps = v.node.steps }
    end
  end
  return result
end
function M.event(p)
  local a = current(p)
  local o = a and a.route.offer
  if o and o.automatic and not o.sent and game.tick < o.expires then
    o.sent, o.expires = true, game.tick + 600
    return { alert = "detour", route = M.status(p) }
  end
end
function M.choose(p, args, automatic)
  local a = current(p)
  local o = a and a.route.offer
  if
    not o
    or o.id ~= args.id
    or game.tick >= o.expires
    or (automatic and not (o.automatic and o.sent))
    or util.dist(a.entity.position, o.origin) > 0.75
    or a.obstacle
  then
    return { error = "stale_route" }
  end
  local leg = o.choices[args.choice]
  if not leg or leg.target then
    return { error = "invalid_exit" }
  end
  start_leg(a, leg)
  return { rerouted = true, x = leg.point.x, y = leg.point.y }
end

local function still_blocked(a, leg)
  local c, e = a.entity, leg.target
  return e.valid
    and not game.is_multiplayer()
    and not c.vehicle
    and util.dist(e.position, leg.original) < 0.01
    and util.dist(c.position, leg.hit) < 0.95
    and c.can_reach_entity(e)
    and obstacle(c, leg.hit, protected(c)) == e
end

function M.step(a)
  local r, c = a.route, a.entity
  if not r.leg and r.last and util.dist(c.position, r.last) > 10 then
    r.last, r.detours = nil, 0
  end
  if a.obstacle then
    stop(a)
    a.state = "CLEARING"
    local ob = a.obstacle
    ob.left = ob.left - 1
    if ob.left <= 0 or not ob.target.valid then
      a.obstacle = nil
      if still_blocked(a, r.leg) and not c.mine_entity(ob.target, false) then
        if game.tick >= (a.next_path_notice or 0) then
          a.path_notice = "I couldn't mine "
            .. ob.target.name
            .. " on my route. Check backpack space and the passage."
          a.next_path_notice = game.tick + 3600
        end
        return "failed"
      end
      r.detours = 0
      M.request(a, false)
    end
    return "walking"
  end
  if r.offer and r.offer.automatic then
    if game.tick >= r.offer.expires then
      start_leg(a, r.offer.choices[1])
    end
    return "walking"
  end
  if r.search then
    local choices = alternatives(a, true)
    if #choices == 0 or r.detours >= 3 then
      if a.task and a.task.mate_follow and game.tick >= (a.next_path_notice or 0) then
        a.path_notice = ("I couldn't find a safe way out at (%d, %d). I'll retry."):format(
          math.floor(c.position.x),
          math.floor(c.position.y)
        )
        a.next_path_notice = game.tick + 3600
      end
      return "failed"
    end
    if #choices >= 2 and not choices[1].target and game.tick >= (a.next_route_help or 0) then
      a.next_route_help = game.tick + 3600
      offer(a, choices, true)
    else
      start_leg(a, choices[1])
    end
    return "walking"
  end
  if a.path_retry_tick and game.tick >= a.path_retry_tick then
    M.request(a, r.fine)
  end
  if not a.path then
    if a.path_req and game.tick - (a.path_req_tick or 0) > 1800 then
      M.blocked(a)
    end
    return "walking"
  end
end
function M.end_leg(a, mining_ticks)
  local r = a.route
  local leg = r.leg
  stop(a)
  if leg.target and still_blocked(a, leg) then
    local ticks = mining_ticks(a.entity, leg.target)
    a.obstacle = { target = leg.target, left = ticks, total = ticks }
  else
    M.request(a, false)
  end
  return "walking"
end

-- Keep a short escape leg when the leader keeps running ahead. Cancel it
-- immediately when they change direction or come back to this side.
function M.redirect(a, goal, threshold)
  if not a.goal or util.dist(a.goal, goal) <= threshold then
    return false
  end
  local r = a.route
  if not r or not (r.leg or r.search or (r.offer and r.offer.automatic) or (r.fine and not a.path)) then
    return true
  end
  local p = a.entity.position
  return (goal.x - p.x) * (a.goal.x - p.x) + (goal.y - p.y) * (a.goal.y - p.y) <= 0
end

function M.progress(a)
  local r = a and a.route
  if not r or not (a.obstacle or r.search or r.leg or r.fine) then
    return
  end
  local sec = math.floor((game.tick - (a.task and a.task.started_tick or game.tick)) / 60)
  local elapsed = ("%dm %02ds"):format(math.floor(sec / 60), sec % 60)
  if a.obstacle then
    local ob = a.obstacle
    return {
      elapsed = elapsed,
      title = "Clearing path",
      phase = "Mining",
      detail = ob.target.valid and ob.target.name or "Checking route",
      ratio = 1 - ob.left / ob.total,
      path = "Resume current task",
    }
  end
  return {
    elapsed = elapsed,
    title = "Walking",
    phase = (r.leg or a.path) and "Taking a detour" or "Finding a way around",
    detail = r.offer and r.offer.automatic and "Choosing an exit"
      or ("Destination  %.0f, %.0f"):format(a.goal.x, a.goal.y),
    path = "Resume current task",
  }
end
return M
