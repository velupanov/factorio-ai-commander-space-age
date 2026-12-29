-- Real, isolated Factorio factory. Fixtures provide initial stock and one
-- remote generator. Nothing touches a line between approval and verification.
local function stage_factory(s, c)
  local f = desktop.force
  s.request_to_generate_chunks({ 128, 128 }, 3)
  s.force_generate_chunk_requests()
  for _, e in pairs(s.find_entities_filtered({ area = { { 70, 70 }, { 189, 189 } } })) do
    if e.type ~= "character" then
      e.destroy()
    end
  end
  local tiles = {}
  for x = 75, 181 do
    for y = 75, 181 do
      tiles[#tiles + 1] = { name = "grass-1", position = { x, y } }
    end
  end
  s.set_tiles(tiles)
  assert(c.teleport({ 128, 128 }))
  c.get_main_inventory().clear()
  for _, name in ipairs({
    "iron-plate",
    "copper-plate",
    "copper-cable",
    "electronic-circuit",
    "long-handed-inserter",
    "splitter",
    "stone-furnace",
    "stone-brick",
    "automation-science-pack",
  }) do
    if f.recipes[name] then
      f.recipes[name].enabled = true
    end
  end
  local function make(name, x, y)
    return assert(s.create_entity({ name = name, position = { x, y }, force = f }))
  end
  desktop.position = { x = 128, y = 128 }
  local _, why = Work.prepare(handlers, desktop, { action = "line", item = "iron-gear-wheel", count = 1 })
  assert(why.error == "grid", api.table_to_json(why))
  local pole = make("small-electric-pole", 106.5, 124.5)
  local gen = make("electric-energy-interface", 104, 124)
  gen.power_production = 500000
  gen.energy = 5000000
  storage.generator = gen
  storage.grid_pole = pole
  storage.grid_tick = _G.game.tick
  storage.box = make("iron-chest", 111.5, 129.5)
  storage.test_phase = "new_grid"
end

local function build_line(c, order, phase)
  local o, r = Work.prepare(handlers, desktop, order)
  assert(o, api.table_to_json(r))
  assert(
    o.line
      and r.connected
      and #o.line.taps >= 1
      and r.need["transport-belt"] >= 2
      and r.need["small-electric-pole"] >= 2
  )
  log("TEST PLAN " .. o.description)
  for k, n in pairs(r.need) do
    assert(c.insert({ name = k, count = n }) == n)
  end
  local text = Work.begin(handlers, desktop, o, true)
  assert(storage.companion_work and storage.companion_work.order, text)
  storage.results = o.line.outputs
  storage.test_phase = phase
end

local function verify_line(s, item)
  for _, pos in ipairs(storage.results) do
    local output = assert(s.find_entity("iron-chest", pos))
    assert(output.get_item_count(item) > 0, item .. " missing from output")
  end
  assert(storage.last_report and storage.last_report:find("Verified production"), storage.last_report)
end

local function test_lines(s, c, phase)
  desktop.position = { x = 128, y = 128 }
  if phase == "new_grid" and _G.game.tick > storage.grid_tick + 35 then
    local order = { action = "line", item = "iron-gear-wheel", count = 2, x = 137, y = 125 }
    local _, why = Work.prepare(handlers, desktop, order)
    assert(why.error == "feeds" and why.feeds["iron-plate"] == 4, api.table_to_json(why))
    storage.box.insert({ name = "iron-plate", count = 200 })
    storage.box.insert({ name = "copper-plate", count = 200 })
    local o, r = Work.prepare(handlers, desktop, order)
    assert(o, api.table_to_json(r))
    assert(o.reserve[storage.box.unit_number]["iron-plate"] == 4)
    storage.box.get_inventory(defines.inventory.chest).clear()
    assert(Work.begin(handlers, desktop, o, true):find("changed"))
    storage.box.destroy()
    assert(Work.begin(handlers, desktop, o, true):find("changed"))
    local box = s.create_entity({ name = "iron-chest", position = { 111.5, 129.5 }, force = desktop.force })
    box.insert({ name = "iron-plate", count = 200 })
    box.insert({ name = "copper-plate", count = 200 })
    storage.box = box
    build_line(c, order, "gear_output")
  elseif phase == "gear_output" then
    verify_line(s, "iron-gear-wheel")
    assert(storage.box.get_item_count("copper-plate") == 200)
    assert(storage.box.get_item_count("iron-plate") < 200)
    -- Reuse the test clearing with no old feed. One real belt, one copper
    -- chest and no cable supplies. The line has to make cable by itself.
    Work.stop(desktop)
    stage_factory(s, c)
    storage.test_phase = "new_circuit"
  elseif phase == "new_circuit" and _G.game.tick > storage.grid_tick + 35 then
    storage.box.insert({ name = "copper-plate", count = 180 })
    for y = 112, 138 do
      local e = assert(s.create_entity({
        name = "transport-belt",
        position = { 117.5, y + 0.5 },
        direction = 8,
        force = desktop.force,
      }))
      assert(e.get_transport_line(1).insert_at_back({ name = "iron-plate", count = 1 }))
    end
    -- Keep the upstream belt supplied while the engineer walks to the site.
    local iron = s.create_entity({ name = "iron-chest", position = { 117.5, 110.5 }, force = desktop.force })
    iron.insert({ name = "iron-plate", count = 300 })
    s.create_entity({ name = "inserter", position = { 117.5, 111.5 }, force = desktop.force, direction = 0 })
    for _, pos in ipairs({ { 108.5, 118.5 }, { 113.5, 114.5 }, { 116.5, 111.5 } }) do
      s.create_entity({ name = "small-electric-pole", position = pos, force = desktop.force })
    end
    storage.original_belt = s.find_entity("transport-belt", { 117.5, 138.5 })
    build_line(c, { action = "line", item = "electronic-circuit", count = 1, x = 135, y = 127 }, "circuit_output")
    local plan = storage.companion_work.order.line
    assert(#plan.taps == 2 and #plan.machines == 2 and plan.intermediates[1] == "copper-cable")
    assert(plan.taps[1].entity.type == "transport-belt" or plan.taps[2].entity.type == "transport-belt")
  elseif phase == "circuit_output" then
    verify_line(s, "electronic-circuit")
    assert(storage.original_belt.valid and storage.original_belt.direction == 8)
    Work.stop(desktop)
    stage_factory(s, c)
    storage.test_phase = "new_furnace"
  elseif phase == "new_furnace" and _G.game.tick > storage.grid_tick + 35 then
    storage.box.insert({ name = "iron-ore", count = 100 })
    local fuel = s.create_entity({ name = "wooden-chest", position = { 130.5, 110.5 }, force = desktop.force })
    fuel.insert({ name = "coal", count = 60 })
    build_line(c, { action = "line", item = "iron-plate", count = 1 }, "plate_output")
  elseif phase == "plate_output" then
    verify_line(s, "iron-plate")
    Work.stop(desktop)
    stage_factory(s, c)
    storage.test_phase = "new_inserter"
  elseif phase == "new_inserter" and _G.game.tick > storage.grid_tick + 35 then
    storage.box.insert({ name = "iron-plate", count = 100 })
    for _, v in ipairs({ { "iron-gear-wheel", 153.5, 118.5 }, { "electronic-circuit", 120.5, 110.5 } }) do
      local e = s.create_entity({ name = "iron-chest", position = { v[2], v[3] }, force = desktop.force })
      e.insert({ name = v[1], count = 100 })
    end
    build_line(c, { action = "line", item = "inserter", count = 1 }, "inserter_output")
    assert(#storage.companion_work.order.line.taps == 3)
  elseif phase == "inserter_output" then
    verify_line(s, "inserter")
    log("CONNECTED_LINE_OK")
    Work.stop(desktop)
    stage_factory(s, c)
    -- A real stalled machine, a live iron supply, poles and one assembler
    -- for a workshop. The engineer starts with no parts and no belts.
    local target = s.create_entity({
      name = "assembling-machine-1",
      position = { 137.5, 130.5 },
      force = desktop.force,
      recipe = "iron-gear-wheel",
    })
    storage.target = target
    storage.box.insert({ name = "iron-plate", count = 300 })
    storage.box.insert({ name = "assembling-machine-1", count = 1 })
    storage.box.insert({ name = "small-electric-pole", count = 35 })
    storage.box.insert({ name = "iron-chest", count = 1 })
    local belt = s.create_entity({
      name = "transport-belt",
      position = { 119.5, 110.5 },
      direction = 4,
      force = desktop.force,
    })
    for _, i in ipairs({ 1, 2 }) do
      for _, f in ipairs({ 0.1, 0.5 }) do
        assert(belt.get_transport_line(i).insert_at(f, { name = "inserter", count = 1 }))
      end
    end
    storage.parts_belt = belt
    storage.test_phase = "new_optimize"
  elseif phase == "new_optimize" and _G.game.tick > storage.grid_tick + 35 then
    local cheap, quick = Work.prepare(handlers, desktop, { action = "optimize" })
    assert(cheap and cheap.handcraft and not cheap.fabricate and not next(quick.missing), api.table_to_json(quick))
    -- Slow manual crafting in this fixture so the same bill now favors
    -- a real powered parts machine, even including the setup trip.
    desktop.force.manual_crafting_speed_modifier = -0.9
    local o, r = Work.prepare(handlers, desktop, { action = "optimize" })
    assert(o, api.table_to_json(r))
    log("LINE_SOURCE_CHOICE_OK " .. c.crafting_speed)
    log("OPTIMIZATION " .. o.description)
    Preview.show(desktop, o)
    local drawing = assert(storage.companion_preview[1])
    assert(drawing.valid and #storage.companion_preview >= #o.build.entities)
    Preview.clear()
    assert(not drawing.valid)
    assert(o.line.target == storage.target and r.repair and r.product == "iron-gear-wheel")
    assert(o.source == "factory" and o.fabricate and o.station_site and o.handcraft, api.table_to_json(r))
    assert(
      r.pickup.inserter >= 2 and not next(r.missing) and r.manufacture["transport-belt"] > 0,
      api.table_to_json(r)
    )
    assert(c.get_main_inventory().is_empty())
    assert(storage.target.products_finished == 0)
    local text = Work.begin(handlers, desktop, o, true)
    assert(storage.companion_work and storage.companion_work.order, text)
    storage.results = o.line.outputs
    storage.workshop = o.station_site
    storage.test_phase = "optimized"
  elseif phase == "optimized" then
    verify_line(s, "iron-gear-wheel")
    assert(storage.target.valid and storage.target.products_finished > 0)
    assert(storage.parts_belt.valid and storage.parts_belt.get_transport_line(1).get_item_count() == 0)
    local site = storage.workshop
    local station = assert(s.find_entity(site.n, { site.x, site.y }))
    assert(station.products_finished > 0 and not station.get_recipe())
    assert(c.crafting_queue_size == 0)
    local reuse = Work.prepare(handlers, desktop, { action = "line", item = "iron-gear-wheel", count = 1 })
    assert(reuse and reuse.station == station)
    desktop.force.manual_crafting_speed_modifier = 0
    log("AUTONOMOUS_WORK_OK")
    Work.stop(desktop)
    stage_factory(s, c)
    -- Automatic selection must depend on real robot coverage AND stock.
    local target = s.create_entity({
      name = "assembling-machine-1",
      position = { 137.5, 130.5 },
      force = desktop.force,
      recipe = "electronic-circuit",
    })
    storage.target = target
    storage.box.insert({ name = "iron-plate", count = 300 })
    local copper =
      assert(s.create_entity({ name = "wooden-chest", position = { 145.5, 114.5 }, force = desktop.force }))
    copper.insert({ name = "copper-plate", count = 200 })
    local port = assert(s.create_entity({ name = "roboport", position = { 122, 118 }, force = desktop.force }))
    port.energy = 100000000
    assert(
      port.get_inventory(defines.inventory.roboport_robot).insert({ name = "construction-robot", count = 30 })
        == 30
    )
    for _, pos in ipairs({ { 112.5, 122.5 }, { 118.5, 119.5 } }) do
      assert(s.create_entity({ name = "small-electric-pole", position = pos, force = desktop.force }))
    end
    storage.provider = assert(
      s.create_entity({ name = "passive-provider-chest", position = { 124.5, 114.5 }, force = desktop.force })
    )
    storage.test_phase = "new_bots"
  elseif phase == "new_bots" and _G.game.tick > storage.grid_tick + 60 then
    local o, r = Work.prepare(handlers, desktop, { action = "optimize" })
    assert(o and not o.bots, api.table_to_json(r))
    local bot, check = Work.prepare(handlers, desktop, { action = "optimize", mode = "bots" })
    assert(bot and bot.bots and next(check.missing), api.table_to_json(check))
    for k, n in pairs(check.need) do
      assert(storage.provider.insert({ name = k, count = n }) == n)
    end
    storage.test_phase = "robot_stock"
    storage.grid_tick = _G.game.tick
  elseif phase == "robot_stock" and _G.game.tick > storage.grid_tick + 30 then
    local o, r = Work.prepare(handlers, desktop, { action = "optimize" })
    local survey = Work.floor(desktop, { "transport-belt", "iron-plate" })
    assert(survey.networks[1].construction == 30 and survey.networks[1].stock["transport-belt"] > 0)
    assert(survey.stock.chests["iron-plate"] == 300 and survey.repairs[1].product == "electronic-circuit")
    assert(o and o.bots and r.robots and not next(r.missing), api.table_to_json(r))
    assert(o.line.target == storage.target and o.line.intermediates[1] == "copper-cable")
    log("BOT OPTIMIZATION " .. o.description)
    Preview.show(desktop, o)
    Preview.clear()
    local text = Work.begin(handlers, desktop, o, true)
    assert(storage.companion_work.order, text)
    storage.results = o.line.outputs
    storage.test_phase = "bots_completed"
  elseif phase == "bots_completed" then
    verify_line(s, "electronic-circuit")
    assert(storage.target.valid and storage.target.products_finished > 0)
    assert(storage.provider.get_item_count("transport-belt") == 0 and c.get_main_inventory().is_empty())
    log("ROBOT_PRODUCTION_OK")
    Work.stop(desktop)
    stage_factory(s, c)
    -- Start a smelting cycle, then let the furnace run dry. The optimizer
    -- must use the previous recipe and power the arms even on a burner.
    local furnace =
      assert(s.create_entity({ name = "stone-furnace", position = { 137, 130 }, force = desktop.force }))
    assert(furnace.get_inventory(defines.inventory.crafter_input).insert({ name = "iron-ore", count = 1 }) == 1)
    assert(furnace.get_fuel_inventory().insert({ name = "coal", count = 1 }) == 1)
    storage.target = furnace
    storage.box.insert({ name = "iron-ore", count = 40 })
    local fuel = s.create_entity({ name = "wooden-chest", position = { 143.5, 118.5 }, force = desktop.force })
    fuel.insert({ name = "coal", count = 80 })
    storage.test_phase = "idle_smelter"
  elseif phase == "idle_smelter" and _G.game.tick > storage.grid_tick + 250 then
    local o, r = Work.prepare(handlers, desktop, { action = "optimize" })
    assert(o and o.line.target == storage.target and o.line.burner, api.table_to_json(r))
    for k, n in pairs(r.need) do
      assert(c.insert({ name = k, count = n }) == n)
    end
    storage.results = o.line.outputs
    assert(Work.begin(handlers, desktop, o, true):find("Starting"))
    storage.test_phase = "restored_furnace"
  elseif phase == "restored_furnace" then
    verify_line(s, "iron-plate")
    assert(storage.target.products_finished >= 2)
    local furnaces = World.tools.map_search(desktop, { name = "stone-furnace", x = 137, y = 130, radius = 2 })
    assert(furnaces.total == 1 and furnaces.rows[1].products_finished >= 2)
    local grid = World.tools.statistics(desktop, { group = "electricity" })
    assert(grid.total > 0 and grid.rows[1].production_w >= 0)
    local flows = World.tools.statistics(desktop, { group = "items", items = { "iron-plate" } })
    assert(flows.rows[1].input_total > 0 and flows.rows[1].input_per_min > 0)
    assert(
      storage.stages.manufacturing and storage.stages.building and storage.stages.robots,
      api.table_to_json(storage.stages)
    )
    log("LIVE_PROGRESS_OK")
    log("FURNACE_REPAIR_OK")
    storage.test_phase = "begin_field"
  end
end
