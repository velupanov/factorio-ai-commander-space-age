-- Inspect the real machines before choosing a project. No changes are made
-- here. Limit the work to one repair and its upstream dependencies per approval.
local S = require("modules.materials")
local Scanner = require("modules.scanner")
local O = {}
local function near(e, pt)
  return math.abs(e.position.x - pt.x) < 1.5 and math.abs(e.position.y - pt.y) < 1.5
end

function O.recipe(e)
  local r = e.get_recipe()
  if not r and e.type == "furnace" and e.previous_recipe then
    local prev = e.previous_recipe.name
    r = type(prev) == "string" and prototypes.recipe[prev] or prev
  end
  return r
end
local function candidate(e, target, origin, balance)
  local r = O.recipe(e)
  if
    not r
    or target and target ~= r.name
    or #r.products ~= 1
    or r.products[1].name ~= r.name
    or not S.simple(r.name)
    or not e.active
    or e.to_be_deconstructed(e.force)
  then
    return
  end
  local p = e.position
  local st = defines.entity_status
  local starved = e.status == st.no_ingredients or e.status == st.item_ingredient_shortage
  local blocked = e.status == st.full_output or e.status == st.not_enough_space_in_output
  local burner = e.name == "stone-furnace" or e.name == "steel-furnace"
  local dark = not burner and not e.electric_network_id
  local dry = burner and e.status == st.no_fuel
  local deficit
  if not (starved or blocked or dark or dry) then
    -- A working consumer can still be limited by an undersized upstream
    -- chain. Require an actual local producer before inferring a deficit.
    if e.status ~= st.working then
      return
    end
    for _, i in pairs(r.ingredients) do
      local b = balance[i.name]
      if b and b.prod > 0 and b.net < 0 and (not deficit or b.net < deficit.net) then
        deficit = { name = i.name, amount = i.amount, net = b.net }
      end
    end
    if not deficit then
      return
    end
  end
  local inv = e.get_inventory(defines.inventory.crafter_input)
  local inputs = {}
  for _, i in pairs(r.ingredients) do
    if i.type ~= "item" or not S.simple(i.name) then
      return
    end
    if deficit and deficit.name == i.name then
      inputs[#inputs + 1] = { name = i.name, amount = i.amount, expand = true }
    elseif (starved or dark or dry) and S.amount(inv, i.name) < i.amount then
      inputs[#inputs + 1] = { name = i.name, amount = i.amount }
    end
  end
  if burner and (dry or e.get_fuel_inventory().is_empty()) then
    inputs[#inputs + 1] = { name = "coal", amount = 1 }
  end
  if #inputs > 4 then
    return
  end
  local outlet = false
  for _, arm in
    pairs(e.surface.find_entities_filtered({ position = p, radius = 4, force = e.force, type = "inserter" }))
  do
    if near(e, arm.pickup_position) then
      outlet = true
      break
    end
  end
  if blocked and outlet then
    return
  end -- don't drain a deliberately backed-up line
  local reason = dry and "no fuel"
    or dark and "no grid connection"
    or blocked and "no output inserter"
    or "missing inputs"
  if deficit then
    reason = ("a theoretical local %s deficit of %g/s"):format(deficit.name, -deficit.net)
  end
  local score = (dry and 350 or 0)
    + (dark and 500 or 0)
    + (starved and 300 or 0)
    + (blocked and 100 or 0)
    + #inputs * 10
  local dist = (origin.x - p.x) ^ 2 + (origin.y - p.y) ^ 2
  return {
    entity = e,
    burner = burner,
    item = r.name,
    inputs = inputs,
    reason = reason,
    outlet = outlet,
    score = score,
    dist = dist,
  }
end

local supported = {
  "assembling-machine-1",
  "assembling-machine-2",
  "assembling-machine-3",
  "boiler",
  "stone-furnace",
  "steel-furnace",
  "electric-furnace",
}

local function protected(e, zones)
  for _, zone in ipairs(zones) do
    local b = zone.box
    if e.position.x >= b[1] and e.position.x < b[3] and e.position.y >= b[2] and e.position.y < b[4] then
      return true
    end
  end
  return false
end

local function dry(e, target)
  return (not target or target == "coal")
    and e.status == defines.entity_status.no_fuel
    and e.active
    and not e.to_be_deconstructed(e.force)
end

local function rank(a, b)
  if a.score ~= b.score then
    return a.score > b.score
  end
  if a.dist ~= b.dist then
    return a.dist < b.dist
  end
  return a.entity.unit_number < b.entity.unit_number
end

-- A map order must identify one of our existing buildings. Never pick a
-- neighboring job or start a new line when the selected target is gone.
function O.at(p, x, y)
  if type(x) ~= "number" or type(y) ~= "number" or not (math.abs(x) <= 1000000 and math.abs(y) <= 1000000) then
    return
  end
  local found =
    p.surface.find_entities_filtered({ position = { x = x, y = y }, name = supported, force = p.force })
  if #found == 1 then
    return found[1]
  end
end

-- Broad searches only score observable faults. The exact worksite audit
-- (including local production balance) is done when a site is selected.
function O.distant(p, target)
  local zones = Scanner.read_map_tags({ surface = p.surface.name }).no_ai
  local choices = {}
  for _, e in pairs(p.surface.find_entities_filtered({ force = p.force, name = supported })) do
    local d = (e.position.x - p.position.x) ^ 2 + (e.position.y - p.position.y) ^ 2
    if d > 48 ^ 2 and not protected(e, zones) then
      if e.type == "boiler" then
        if dry(e, target) then
          choices[#choices + 1] = { entity = e, item = "coal", dist = d, score = 350, reason = "no fuel" }
        end
      else
        local c = candidate(e, target, p.position, {})
        if c then
          choices[#choices + 1] = c
        end
      end
    end
  end
  table.sort(choices, rank)
  return choices
end

function O.scan(p, target, focus)
  local zones = Scanner.read_map_tags({ surface = p.surface.name }).no_ai
  local choices = {}
  local audit = Scanner.audit_existing_factory({ surface = p.surface.name, center = p.position, radius = 48 })
  local factories = 0
  local boiler
  local entities = focus and { focus }
    or p.surface.find_entities_filtered({
      position = p.position,
      radius = 48,
      force = p.force,
      name = supported,
      limit = 512,
    })
  for _, e in ipairs(entities) do
    if not protected(e, zones) then
      if e.type == "boiler" then
        if dry(e, focus and target or nil) and (focus or not target) then
          boiler = e
        end
      else
        factories = factories + 1
        local c = candidate(e, target, p.position, audit.balance)
        if c then
          choices[#choices + 1] = c
        end
      end
    end
  end
  table.sort(choices, rank)
  return choices, factories, boiler
end
return O
