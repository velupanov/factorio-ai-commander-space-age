-- Save-local observations. Rebuild the index on the first playable tick after
-- load. No inventory snapshot, remote session or Lua iterator goes into a save.
local Scanner = require("modules.scanner")
local World = require("modules.world_map")
local util = require("modules.util")
local F = {}
local cache, discovered = {}, {}
local machines = { "assembling-machine", "furnace", "mining-drill", "rocket-silo" }
local containers = { "container", "logistic-container" }
local intervals = { corpses = 120, chests = 180, outputs = 300, belts = 600 }
local types =
  { corpses = { "character-corpse" }, chests = containers, outputs = machines, belts = { "transport-belt" } }
local groups = { "chests", "outputs", "belts", "corpses" }

local function key(p)
  return p.force.index .. "/" .. p.surface.index
end

function F.protected(e, zones)
  local pos = e.position
  for _, zone in ipairs(zones) do
    local b = zone.box
    if pos.x >= b[1] and pos.x < b[3] and pos.y >= b[2] and pos.y < b[4] then
      return true
    end
  end
  return false
end

-- Character corpses are neutral, including the player's own.
function F.ours(e, force)
  if e.type ~= "character-corpse" then
    return e.force == force
  end
  local index = e.character_corpse_player_index
  local st = storage.companion_work or storage.companion_blueprints
  return (st and st.owner == index) or index == 65536 or not index
end
function F.allowed(e)
  if e.type == "character-corpse" then
    return e.get_inventory(defines.inventory.character_corpse) ~= nil
  end
  if e.to_be_deconstructed() then
    return false
  end
  if e.type == "logistic-container" then
    local mode = e.prototype.logistic_mode
    return mode == "passive-provider" or mode == "active-provider" or mode == "storage"
  end
  return e.type ~= "rocket-silo"
end

local function describe(e, group)
  local recipe
  local items, special = {}, {}
  local function read(inv)
    if inv then
      for _, stack in pairs(inv.get_contents()) do
        if not stack.quality or stack.quality == "normal" then
          items[stack.name] = (items[stack.name] or 0) + stack.count
        elseif group ~= "belts" then
          special[stack.name .. "/" .. stack.quality] = true
        end
      end
    end
  end
  if group == "corpses" then
    read(e.get_inventory(defines.inventory.character_corpse))
  elseif group == "chests" then
    read(e.get_inventory(defines.inventory.chest))
  elseif group == "belts" then
    read(e.get_transport_line(1))
    read(e.get_transport_line(2))
  else
    if e.type == "mining-drill" then
      local ore = e.mining_target
      recipe = ore and ore.valid and ore.name or nil
    else
      local r = e.get_recipe()
      if r then
        recipe = r.name
      elseif e.type == "furnace" and e.previous_recipe then
        local last = e.previous_recipe.name
        recipe = type(last) == "string" and last or last.name
      end
    end
    read(e.get_output_inventory())
  end
  return items, recipe, special
end

local function scan(p, group, zones)
  return {
    entries = group == "corpses" and p.surface.find_entities_filtered({ type = types[group] })
      or p.surface.find_entities_filtered({ force = p.force, type = types[group] }),
    started = game.tick,
    index = 1,
    zones = zones,
    totals = {},
    by_item = {},
    producers = {},
    examples = {},
    recipes = {},
    production = {},
    count = 0,
  }
end

local function observe(t, e, group)
  if not e.valid or F.protected(e, t.zones) then
    return
  end
  local contents, recipe, special = describe(e, group)
  t.count = t.count + 1
  if recipe then
    t.recipes[recipe] = (t.recipes[recipe] or 0) + 1
    if e.type == "assembling-machine" or e.type == "furnace" then
      local pool = t.producers[recipe] or {}
      pool[#pool + 1] = e
      t.producers[recipe] = pool
    end
    if not t.production[recipe] then
      t.production[recipe] = { item = recipe, x = e.position.x, y = e.position.y, name = e.name }
    end
  end
  if not F.allowed(e) then
    return
  end
  for key in pairs(special) do
    local list = t.by_item[key] or {}
    list[#list + 1] = e
    t.by_item[key] = list
  end
  for name, n in pairs(contents) do
    t.totals[name] = (t.totals[name] or 0) + n
    local list = t.by_item[name] or {}
    list[#list + 1] = e
    t.by_item[name] = list
    if not t.examples[name] or t.examples[name].count < n then
      t.examples[name] = { item = name, count = n, x = e.position.x, y = e.position.y, name = e.name }
    end
  end
end

-- Keep the previous complete scan available while building its replacement.
-- Chests and production equipment refresh independently of large belt networks.
local function update(p)
  local k = key(p)
  local state = cache[k]
  if not state or state.surface ~= p.surface or state.force ~= p.force then
    state = { surface = p.surface, force = p.force, ready = {}, building = {}, dirty = {} }
    cache[k] = state
  end
  if state.tick == game.tick then
    return state
  end
  state.tick = game.tick
  local zones
  for _, group in ipairs(groups) do
    local old, task = state.ready[group], state.building[group]
    if
      not task
      and (
        not old
        or game.tick - old.finished >= intervals[group]
        or (state.dirty[group] and state.dirty[group] >= old.started)
      )
    then
      zones = zones or Scanner.read_map_tags({ surface = p.surface.name }).no_ai
      task = scan(p, group, zones)
      state.building[group] = task
    end
    if task then
      local limit = math.min(#task.entries, task.index + (group == "belts" and 127 or 63))
      for i = task.index, limit do
        local e = task.entries[i]
        if e.valid and e.surface == p.surface and F.ours(e, p.force) then
          observe(task, e, group)
        end
      end
      task.index = limit + 1
      if limit >= #task.entries then
        task.finished = game.tick
        task.zones = nil
        state.ready[group], state.building[group] = task, nil
      end
    end
  end
  return state
end

function F.changed(e)
  if not e or not e.valid then
    return
  end
  if e.type == "character-corpse" then
    for _, state in pairs(cache) do
      if state.surface == e.surface then
        state.dirty.corpses = game.tick
      end
    end
    return
  end
  local k = key(e)
  local state = cache[k]
  if state then
    -- Coalesce placement bursts. Inventory contents also refresh on a timer.
    for group, names in pairs(types) do
      for _, ty in ipairs(names) do
        if e.type == ty and (not state.dirty[group] or game.tick - state.dirty[group] >= 60) then
          state.dirty[group] = game.tick
        end
      end
    end
  end
end

function F.tick(p)
  update(p)
  -- Inventory other explored factories too. Their stock is never included
  -- in a bill for this surface.
  local next_scan = discovered[p.force.index]
  if not next_scan or game.tick >= next_scan then
    discovered[p.force.index] = game.tick + 3600
    for _, s in pairs(game.surfaces) do
      if
        s ~= p.surface
        and s.find_entities_filtered({
          force = p.force,
          type = {
            "assembling-machine",
            "furnace",
            "mining-drill",
            "container",
            "logistic-container",
            "rocket-silo",
          },
          limit = 1,
        })[1]
        and World.explored(p, s)
      then
        update({ force = p.force, surface = s })
      end
    end
  end
  -- Continue scans of other visited surfaces without moving or charting.
  for _, state in pairs(cache) do
    if state.surface ~= p.surface and state.surface.valid and state.force == p.force then
      update(state)
    end
  end
end

local function slice(state, group)
  return state.ready[group] or state.building[group]
end

local function relevant(source, group)
  return source == "factory"
    or source == "fetch" and group == "chests"
    or source == "collect" and group == "outputs"
    or source == "belt" and group == "belts"
end

-- The index suggests locations only. The caller reads live counts, checks
-- reservations and walks to a source before any transfer.
function F.sources(p, source, item)
  local state = update(p)
  local rows, scanning = {}, false
  for _, group in ipairs(groups) do
    if relevant(source, group) then
      local current = slice(state, group)
      if not current.finished then
        scanning = true
      end
      for _, e in ipairs(current.by_item[item] or {}) do
        if e.valid and e.surface == p.surface and F.ours(e, p.force) and F.allowed(e) then
          rows[#rows + 1] = e
        end
      end
    end
  end
  return rows, scanning
end

function F.producers(p, item)
  return slice(update(p), "outputs").producers[item] or {}
end

function F.scanning(p)
  local state = cache[key(p)]
  return state and not (state.ready.chests and state.ready.belts and state.ready.outputs and state.ready.corpses)
end

local function summary(p, secondary)
  local state = update(p)
  local out = { surface = p.surface.index, scanning = false, samples = {} }
  for _, group in ipairs(groups) do
    local data = slice(state, group)
    out[group] = data.totals
    out[group .. "_count"] = data.count
    if not data.finished then
      out.scanning = true
    end
    local examples = group == "outputs" and data.production or data.examples
    if group == "outputs" then
      out.recipes = data.recipes
    end
    local keys = secondary and {} or util.sorted_keys(examples)
    for i = 1, math.min(#keys, group == "belts" and 8 or 40) do
      local r = examples[keys[i]]
      out.samples[#out.samples + 1] =
        { group = group, item = r.item, name = r.name, x = r.x, y = r.y, count = r.count }
    end
  end
  if not secondary then
    out.other_surfaces = {}
    for _, state in pairs(cache) do
      if state.surface ~= p.surface and state.surface.valid and state.force == p.force then
        out.other_surfaces[#out.other_surfaces + 1] = summary(state, true)
      end
    end
    table.sort(out.other_surfaces, function(a, b)
      return a.surface < b.surface
    end)
  end
  return out
end
F.summary = summary

-- Exact stock and locations are paged locally. Permit queries on explored
-- surfaces, but supply collection never crosses the engineer's surface.
function F.lookup(player, a)
  local p = { surface = World.surface(player, a), force = player.force }
  local state = update(p)
  local cursor = a.offset or 0
  assert(type(cursor) == "number" and cursor >= 0 and cursor == math.floor(cursor))
  assert(not a.kind or types[a.kind] or a.kind == "production")
  assert(not a.item or type(a.item) == "string")
  local out = { surface = p.surface.index, total = 0, rows = {}, scanning = false }
  local zones = Scanner.read_map_tags({ surface = p.surface.name }).no_ai
  for _, group in ipairs(groups) do
    if not a.kind or a.kind == group or a.kind == "production" and group == "outputs" then
      local data = slice(state, group)
      if not data.finished then
        out.scanning = true
      end
      local indexed = group == "belts" and a.item
      local list = indexed and (data.by_item[a.item] or {}) or data.entries
      for _, e in ipairs(list) do
        if e.valid and F.ours(e, p.force) and e.surface == p.surface and not F.protected(e, zones) then
          local contents, recipe, special = describe(e, group)
          if
            (a.kind ~= "production" or recipe)
            and (not a.item or (a.kind ~= "production" and contents[a.item]) or recipe == a.item)
            and (group ~= "belts" or next(contents))
          then
            out.total = out.total + 1
            if out.total > cursor and #out.rows < 40 then
              out.rows[#out.rows + 1] = {
                group = group,
                x = e.position.x,
                y = e.position.y,
                name = e.name,
                recipe = recipe,
                contents = contents,
                eligible = F.allowed(e),
              }
            end
          end
        end
      end
    end
  end
  if out.total > cursor + #out.rows then
    out.next_offset = cursor + #out.rows
  end
  return out
end
return F
