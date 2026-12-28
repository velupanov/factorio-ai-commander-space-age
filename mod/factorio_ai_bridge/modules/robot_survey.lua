-- The terrain packet goes only to the local geometry solver. No map names,
-- blueprint text, circuit labels, inventory metadata or arbitrary settings.
local L = require("modules.robot_sites")
local Power = require("modules.line_routes")
local Factory = require("modules.factory_state")
local util = require("modules.util")
local R = {}
local samples = {}
local function xy(q)
  return { q.x, q.y }
end
local function active(e)
  local c = e.logistic_cell
  return c and c.valid and c.transmitting and e.energy > 0 and c.logistic_network
end
R.active = active
local function ports(p)
  return p.surface.find_entities_filtered({ type = "roboport", force = p.force })
end
function R.sample(p)
  if game.tick % 300 ~= 0 then
    return
  end
  for _, e in pairs(ports(p)) do
    local cell = e.logistic_cell
    if cell then
      local prev = samples[e.unit_number]
      local n = cell.to_charge_robot_count
      local recent = prev and game.tick - prev.tick <= 360
      samples[e.unit_number] = {
        tick = game.tick,
        mean = recent and (0.65 * prev.mean + 0.35 * n) or n,
        streak = n > 0 and (recent and prev.streak + 1 or 1) or 0,
      }
    end
  end
end
local function stats(p, at)
  local out = {
    requester_chests = p.force.recipes["requester-chest"] and p.force.recipes["requester-chest"].enabled or false,
    ports = 0,
    networks = 0,
    construction = 0,
    logistic = 0,
    free_construction = 0,
    free_logistic = 0,
    charging = 0,
    waiting = 0,
    offline = 0,
    rows = {},
    repair_packs = 0,
  }
  local nets, all = {}, ports(p)
  table.sort(all, function(a, b)
    return util.dist(a.position, at) < util.dist(b.position, at)
  end)
  local root
  for _, e in ipairs(all) do
    local cell, net = e.logistic_cell, active(e)
    local sample = samples[e.unit_number]
    local row = {
      x = e.position.x,
      y = e.position.y,
      online = net ~= nil and net ~= false,
      charging = cell and cell.charging_robot_count or 0,
      waiting = cell and cell.to_charge_robot_count or 0,
      streak = sample and sample.streak or 0,
    }
    row.average = sample and math.floor(sample.mean * 10 + 0.5) / 10 or row.waiting
    out.ports = out.ports + 1
    out.charging = out.charging + row.charging
    out.waiting = out.waiting + row.waiting
    if net then
      root = root or net
      row.id = net.network_id
      if not nets[row.id] then
        nets[row.id] = true
        out.networks = out.networks + 1
        out.construction = out.construction + net.all_construction_robots
        out.logistic = out.logistic + net.all_logistic_robots
        out.free_construction = out.free_construction + net.available_construction_robots
        out.free_logistic = out.free_logistic + net.available_logistic_robots
        out.repair_packs = out.repair_packs + net.get_item_count({ name = "repair-pack", quality = "normal" })
      end
      local managed = (storage.companion_robot_factories or {})[e.unit_number]
      if managed then
        row.target_logistic = managed.logistic
        row.target_construction = managed.construction
      end
      row.logistic = net.all_logistic_robots
      row.construction = net.all_construction_robots
    else
      out.offline = out.offline + 1
    end
    if #out.rows < 64 then
      out.rows[#out.rows + 1] = row
    end
    if row.waiting > 0 and (not out.hot or row.waiting > out.hot.waiting) then
      out.hot = row
    end
  end
  return out, all, root
end
local function ore(p, name, at)
  local best, dist
  if
    name ~= "iron-ore"
    and name ~= "copper-ore"
    and name ~= "coal"
    and name ~= "stone"
    and name ~= "uranium-ore"
  then
    return
  end
  for c in p.surface.get_chunks() do
    local x, y = c.x * 32, c.y * 32
    local d = util.dist(at, { x = x + 16, y = y + 16 })
    if d > 32 and d <= 2000 and (not dist or d < dist) and p.force.is_chunk_charted(p.surface, c) then
      local es = p.surface.find_entities_filtered({
        area = { { x, y }, { x + 32, y + 32 } },
        name = name,
        type = "resource",
        limit = 32,
      })
      if #es >= 8 and not p.surface.find_logistic_network_by_position(es[1].position, p.force) then
        best, dist = es[1].position, d
      end
    end
  end
  return best
end
local function terrain(p, w, input)
  local b = input.bounds
  local s = p.surface
  local blocked, water, poles = {}, {}, {}
  input.blocked, input.water, input.poles = blocked, water, poles
  for _, v in pairs(w.zones) do
    blocked[#blocked + 1] = v.box
  end
  for _, r in ipairs(w.services) do
    blocked[#blocked + 1] = L.box(r)
  end
  local function forbid(q)
    local x, y = math.floor(q.x), math.floor(q.y)
    blocked[#blocked + 1] = { x, y, x + 1, y + 1 }
  end
  -- Fetch water only for charted chunks. Unexplored chunks are obstacles.
  for i = math.floor(b[1] / 32), math.floor((b[3] - 1) / 32) do
    for j = math.floor(b[2] / 32), math.floor((b[4] - 1) / 32) do
      local x, y = i * 32, j * 32
      if not p.force.is_chunk_charted(p.surface, { i, j }) then
        blocked[#blocked + 1] = { x, y, x + 32, y + 32 }
      else
        local box = { { x, y }, { x + 32, y + 32 } }
        local mask = {}
        for _, tile in pairs(s.find_tiles_filtered({ area = box, collision_mask = "water_tile" })) do
          local q = tile.position
          mask[q.y] = mask[q.y] or {}
          mask[q.y][q.x] = true
        end
        for yy, row in pairs(mask) do
          local first
          for xx = x, x + 32 do
            if row[xx] then
              first = first or xx
            elseif first then
              water[#water + 1] = { first, yy, xx, yy + 1 }
              first = nil
            end
          end
        end
        for _, e in pairs(s.find_entities_filtered({ area = box })) do
          local t = e.type
          if
            t ~= "resource"
            and t ~= "fish"
            and t ~= "corpse"
            and t ~= "item-entity"
            and t ~= "smoke"
            and t ~= "logistic-robot"
            and t ~= "construction-robot"
            and t ~= "character"
          then
            local q = e.position
            if q.x >= x and q.x < x + 32 and q.y >= y and q.y < y + 32 then
              local r = e.bounding_box
              blocked[#blocked + 1] = {
                math.floor(r.left_top.x),
                math.floor(r.left_top.y),
                math.ceil(r.right_bottom.x),
                math.ceil(r.right_bottom.y),
              }
              if t == "inserter" then
                forbid(e.pickup_position)
                forbid(e.drop_position)
              end
              if t == "electric-pole" and Power.powered(e) and L.allowed(p, e, w.zones) then
                poles[#poles + 1] = { e.name, q.x, q.y }
              end
            end
          end
        end
        if #water + #blocked > 85000 then
          return "robot_size"
        end
      end
    end
  end
  if #poles == 0 then
    return "grid"
  end
end
local buildings = {
  "assembling-machine",
  "furnace",
  "lab",
  "mining-drill",
  "beacon",
  "rocket-silo",
  "container",
  "logistic-container",
  "boiler",
  "generator",
  "ammo-turret",
  "wall",
  "radar",
  "train-stop",
  "electric-turret",
  "fluid-turret",
  "accumulator",
  "solar-panel",
  "agricultural-tower",
}
local function valid(n)
  return type(n) == "number" and math.abs(n) < 1000000
end
local function num(n, max)
  return valid(n) and n % 1 == 0 and n >= 0 and n <= max
end
local function within(q, b)
  return q.x >= b[1] and q.y >= b[2] and q.x < b[3] and q.y < b[4]
end
function R.make(p, a)
  local op = a.op
  if (a.x or a.y) and not (valid(a.x) and valid(a.y)) then
    return nil, "range"
  end
  if a.radius and (not num(a.radius, 300) or a.radius < 4) then
    return nil, "range"
  end
  if not (num(a.construction or 0, 2000) and num(a.logistic or 0, 2000) and num(a.count or 0, 500)) then
    return nil, "item"
  end
  local at = a.x and { x = a.x, y = a.y } or p.position
  local out, all, net = stats(p, at)
  if op == "status" then
    return { report = out }
  end
  if op == "extend" and not a.x then
    at = ore(p, a.item, p.position)
    if not at then
      return nil, "ore"
    end
    out, all, net = stats(p, at)
  end
  local w = {
    op = op,
    center = at,
    services = {},
    reserved = {},
    zones = L.zones(p),
    logistic = net and net.all_logistic_robots or 0,
    report = out,
    owner = p.index,
    surface = p.surface.index,
    tick = game.tick,
  }
  local input = {
    goals = {},
    anchors = {},
    loads = {},
    ports = {},
    big = p.force.recipes["big-electric-pole"].enabled,
    small = not p.force.recipes["medium-electric-pole"].enabled,
  }
  local x0, y0, x1, y1 = at.x, at.y, at.x, at.y
  local function include(q)
    x0, y0, x1, y1 = math.min(x0, q.x), math.min(y0, q.y), math.max(x1, q.x), math.max(y1, q.y)
  end
  local unique = {}
  local function goal(q)
    include(q)
    local k = q.x .. ":" .. q.y
    if not unique[k] then
      input.goals[#input.goals + 1] = xy(q)
      unique[k] = true
    end
  end
  local reason
  local primary
  w.initial = net and net.all_construction_robots + net.all_logistic_robots or 0
  for _, e in ipairs(all) do
    if net and active(e) == net and L.allowed(p, e, w.zones) then
      primary = e
      break
    end
  end
  if op == "extend" then
    if not primary then
      return nil, "robot_start"
    end
    goal(at)
  elseif op == "fleet" then
    -- Only reuse lines we installed. Pin each output arm and the current
    -- threshold so a later manual edit cannot be overwritten by an old plan.
    local con, log = a.construction or 25, a.logistic or 50
    if con + log == 0 then
      return nil, "item"
    end
    for _, e in ipairs(all) do
      local f = (storage.companion_robot_factories or {})[e.unit_number]
      if net and f and active(e) == net then
        w.tune = { entity = e, pos = e.position, arms = f.arms, construction = con, logistic = log }
        if not L.can_tune(p, w.tune, w.zones) then
          return nil, "site_changed"
        end
        if con == f.construction and log == f.logistic then
          local s = storage.companion_work
          if not (f.feeds and f.feeds[1]) or (s and s.refill and s.refill[e.unit_number]) then
            return nil, "robot_managed"
          end
          w.resume = true
        end
        w.center = e.position
        return w
      end
    end
    reason = L.factory(p, w, at, a)
  elseif op == "request" then
    if not a.x then
      return nil, "range"
    end
    if not out.requester_chests then
      return nil, "robot_research"
    end
    reason = L.configure(p, w, at, a)
    goal(w.edit and w.edit.pos or at)
  elseif op == "load" then
    if not primary or (a.logistic or 0) + (a.construction or 0) < 1 then
      return nil, "robot_start"
    end
    w.load = {
      entity = primary,
      pos = primary.position,
      seed = { ["logistic-robot"] = a.logistic or 0, ["construction-robot"] = a.construction or 0 },
    }
    return w
  elseif op == "cover" or op == "optimize" or op == "defend" then
    local targets = {}
    local filter = { type = buildings, force = p.force }
    if a.radius then
      filter.area = { { at.x - a.radius, at.y - a.radius }, { at.x + a.radius, at.y + a.radius } }
    end
    for _, e in pairs(p.surface.find_entities_filtered(filter)) do
      if (op ~= "defend" or e.type == "wall" or e.type == "ammo-turret") and not Factory.protected(e, w.zones) then
        if e.name == "gun-turret" then
          targets[#targets + 1] = e
        end
        goal(e.position)
      end
    end
    if op == "defend" then
      if #input.goals == 0 then
        return nil, "robot_perimeter"
      end
      if not out.requester_chests then
        return nil, "robot_research"
      end
      reason = L.perimeter(p, w, targets, a.item or "firearm-magazine")
      if not reason then
        local stock = { ["repair-pack"] = a.count or 20 }
        if #w.guns > 0 then
          stock[w.ammo] = math.min(500, #w.guns * 10)
        end
        w.depot = L.depot(p, w, at, stock)
        if not w.depot then
          return nil, "conflict"
        end
        local seed = {}
        if not net or net.all_construction_robots == 0 then
          seed["construction-robot"] = 2
        end
        if #w.guns > 0 and w.logistic == 0 then
          seed["logistic-robot"] = 2
        end
        if next(seed) then
          local new = L.port(p, w, at)
          if not new then
            return nil, "conflict"
          end
          new.seed = seed
        end
      end
    end
    if (#input.goals == 0 and not primary) or op == "cover" then
      goal(at)
    end
    if op == "cover" and a.radius then
      local d = a.radius
      for x = -d, d, 12 do
        for y = -d, d, 12 do
          goal({ x = at.x + x, y = at.y + y })
        end
      end
      for v = -d, d, 12 do
        goal({ x = at.x + d, y = at.y + v })
        goal({ x = at.x + v, y = at.y + d })
      end
      goal({ x = at.x + d, y = at.y + d })
    end
    if op == "optimize" then
      for _, e in ipairs(all) do
        if L.allowed(p, e, w.zones) and (not a.radius or util.dist(at, e.position) <= a.radius) then
          local c = e.logistic_cell
          if not Power.powered(e) then
            input.loads[#input.loads + 1] = { e.position.x, e.position.y, 2 }
            w.repower = w.repower or {}
            w.repower[#w.repower + 1] = e
            include(e.position)
          elseif c and c.to_charge_robot_count > 0 then
            local sample = samples[e.unit_number]
            local sustained = sample and sample.streak >= 2
            local n = sustained and math.min(3, math.ceil(math.max(c.to_charge_robot_count, sample.mean) / 4))
              or (c.to_charge_robot_count >= 4 and 1 or 0)
            for _ = 1, n do
              if not L.port(p, w, e.position, 10) then
                break
              end
              w.chargers = (w.chargers or 0) + 1
            end
          end
        end
      end
    end
    -- Large surfaces have sparse outposts. Route to the actual buildings
    -- instead of filling the rectangle of empty land between them.
    if x1 - x0 <= 600 and y1 - y0 <= 600 then
      input.grid = { math.floor(x0) - 6, math.floor(y0) - 6, math.ceil(x1) + 7, math.ceil(y1) + 7 }
    end
  else
    return nil, "item"
  end
  if reason then
    return nil, reason
  end
  for _, r in ipairs(w.services) do
    local q = r.position
    include(q)
    if r.name == "roboport" then
      input.anchors[#input.anchors + 1] = xy(q)
    end
    if r.name == "roboport" or r.recipe or r.name == "inserter" then
      input.loads[#input.loads + 1] = { q.x, q.y, prototypes.entity[r.name].tile_width / 2 }
    end
    if r.requests or r.name == "passive-provider-chest" then
      goal(q)
    end
  end
  if primary then
    include(primary.position)
    w.primary = primary
  end
  local b = { math.floor(x0) - 38, math.floor(y0) - 38, math.ceil(x1) + 39, math.ceil(y1) + 39 }
  if (b[3] - b[1]) * (b[4] - b[2]) > 4500000 or #input.goals > 65536 then
    return nil, "robot_size"
  end
  input.bounds = b
  for _, e in ipairs(all) do
    if net and active(e) and within(e.position, b) and L.allowed(p, e, w.zones) then
      if active(e) == net then
        input.ports[#input.ports + 1] = xy(e.position)
      elseif
        (op == "cover" or op == "optimize")
        and #input.anchors < 128
        and (not a.radius or math.max(math.abs(at.x - e.position.x), math.abs(at.y - e.position.y)) <= a.radius)
      then
        input.anchors[#input.anchors + 1] = xy(e.position)
      end
    end
  end
  local why = terrain(p, w, input)
  if why then
    return nil, why
  end
  w.bounds, w.goals = b, input.goals
  return w, nil, input
end
return R
