-- The player stays at home. No approval or handoff occurs in the supply run.
local function stage_stock(s, c)
  Work.stop(desktop)
  stage_factory(s, c)
  -- Discard the distant repair fixture so its live output cannot satisfy
  -- a deliberate shortage or the fresh-batch check on this isolated map.
  for _, e in pairs(s.find_entities_filtered({ area = { { 280, 60 }, { 910, 200 } }, force = desktop.force })) do
    if e.type ~= "character" then
      e.destroy()
    end
  end
  s.request_to_generate_chunks({ 224, 128 }, 3)
  s.force_generate_chunk_requests()
  for _, e in pairs(s.find_entities_filtered({ area = { { 180, 72 }, { 277, 187 } } })) do
    if e.type ~= "character" then
      e.destroy()
    end
  end
  local tiles = {}
  for x = 180, 265 do
    for y = 108, 151 do
      tiles[#tiles + 1] = { name = "grass-1", position = { x, y } }
    end
  end
  s.set_tiles(tiles)
  local function create(name, x, y, recipe)
    return assert(s.create_entity({ name = name, position = { x, y }, force = desktop.force, recipe = recipe }))
  end
  local t = {
    first = create("iron-chest", 207.5, 128.5),
    second = create("steel-chest", 243.5, 128.5),
    tick = _G.game.tick,
  }
  t.producer = create("assembling-machine-1", 222.5, 134.5, "iron-gear-wheel")
  t.first.insert({ name = "solar-panel", count = 1 })
  t.second.insert({ name = "solar-panel", count = 2 })
  t.second.insert({ name = "stone-brick", count = 7 })
  t.producer.get_output_inventory().insert({ name = "iron-gear-wheel", count = 3 })
  Factory.changed(t.second)
  storage.stock_test = t
  storage.test_leader = { surface = s, position = { x = 128, y = 128 }, connected = true }
  storage.test_phase = "stock_load"
end

local function test_stock(s, c, phase)
  local t = storage.stock_test
  local sid = string.rep("f", 32)
  local function call(name, args)
    return dispatch(handlers, desktop, { cmd = name, args = args, session = sid }, sid, 45678)
  end
  if
    phase == "stock_bp"
    or phase == "stock_shared"
    or phase == "stock_prep_queue"
    or phase == "stock_queue"
    or phase == "stock_far"
    or phase == "stock_unbounded"
  then
    return test_blueprints(s, c, phase, call)
  end
  if phase == "stock_load" and _G.game.tick - t.tick > 320 then
    link(desktop)
    call("poll")
    action(desktop, "send", "Build a solar panel")
    local ctx = assert(call("poll").context)
    assert(ctx.catalog.chests["solar-panel"] == 3 and ctx.catalog.recipes["iron-gear-wheel"] >= 1)
    local sources = call("factory_lookup", { kind = "chests", item = "solar-panel" })
    assert(sources.total == 2 and #sources.rows == 2)
    local gears = call("factory_lookup", { kind = "production", item = "iron-gear-wheel" })
    local known = false
    for _, v in ipairs(gears.rows) do
      if v.x == 222.5 and v.contents["iron-gear-wheel"] == 3 then
        known = true
      end
    end
    assert(known and not pending and not storage.companion_work)
    local args = { action = "solar", entities = { { n = "solar-panel", x = 135.5, y = 130.5 } } }
    local result = call("propose", args)
    assert(
      result.started and not result.approval and not pending and not next(result.missing),
      api.table_to_json(result)
    )
    assert(result.remote["solar-panel"].x == 207.5)
    assert(call("propose", { action = "stop" }).error == "no_request")
    assert(call("reply", { message = "Fetching the solar panel." }).sent)
    assert(call("propose", { action = "stop" }).error == "no_request")
    storage.test_phase = "stock_build"
    log("FACTORY_INDEX_OK")
  elseif phase == "stock_build" then
    local work = storage.companion_work
    if work and work.order then
      local o = work.order
      assert(not pending and o.stage ~= "waiting")
      if not t.empty and c.position.x > 150 then
        t.empty = true
        assert(t.first.remove_item({ name = "solar-panel", count = 1 }) == 1)
      end
      if c.position.x > 229 then
        t.arrived = true
      end
      if o.stage == "returning_parts" then
        assert(c.get_item_count("solar-panel") == 1)
        t.returned = true
      end
      return
    end
    assert(t.arrived and t.returned and t.empty, storage.last_report)
    assert(s.find_entity("solar-panel", { 135.5, 130.5 }))
    assert(t.second.get_item_count("solar-panel") == 1 and c.get_item_count("solar-panel") == 0)
    assert(desktop.position.x == 128)
    log("REMOTE_STOCK_BUILD_OK")
    action(desktop, "send", "collect iron-gear-wheel 2")
    assert(call("poll").event.question)
    local r = call("propose", { action = "collect", item = "iron-gear-wheel", count = 2 })
    assert(r.started and not pending and not next(r.missing), api.table_to_json(r))
    call("reply", { message = "Collecting." })
    storage.test_phase = "stock_collect"
  elseif phase == "stock_collect" and not storage.companion_work.order then
    assert(
      c.get_item_count("iron-gear-wheel") == 2
        and t.producer.get_output_inventory().get_item_count("iron-gear-wheel") == 1
    )
    local q = call("factory_lookup", { kind = "chests", item = "solar-panel" })
    assert(q.total == 1 and q.rows[1].contents["solar-panel"] == 1)
    log("REMOTE_OUTPUT_OK")
    t.producer.get_output_inventory().clear()
    -- This completed output is a detour. The local machine will finish
    -- before a round trip, including when the player is still back home.
    t.detour = assert(s.create_entity({ name = "iron-chest", force = desktop.force, position = { 262.5, 147.5 } }))
    t.detour.insert({ name = "iron-gear-wheel", count = 2 })
    storage.companion_outputs = storage.companion_outputs or {}
    storage.companion_outputs[t.detour.unit_number] = t.detour
    local grid = assert(
      s.create_entity({ name = "electric-energy-interface", position = { 222, 141 }, force = desktop.force })
    )
    grid.power_production = 500000
    grid.energy = 5000000
    assert(s.create_entity({ name = "substation", position = { 222, 139 }, force = desktop.force }))
    assert(
      t.producer.get_inventory(defines.inventory.crafter_input).insert({ name = "iron-plate", count = 2 }) == 2
    )
    storage.test_phase = "stock_batch"
  elseif phase == "stock_batch" and t.producer.is_crafting() then
    action(desktop, "send", "collect iron-gear-wheel 1")
    assert(call("poll").event.question)
    local r = call("propose", { action = "collect", item = "iron-gear-wheel", count = 1 })
    assert(
      r.started and not pending and not next(r.missing) and r.in_production["iron-gear-wheel"] == 1,
      api.table_to_json(r)
    )
    call("reply", { message = "Collecting fresh output." })
    storage.test_phase = "stock_producing"
  elseif phase == "stock_producing" then
    local o = storage.companion_work.order
    if o then
      assert(o.stage ~= "waiting")
      return
    end
    assert(c.get_item_count("iron-gear-wheel") == 3)
    assert(t.detour.get_item_count("iron-gear-wheel") == 2)
    storage.companion_outputs[t.detour.unit_number] = nil
    t.detour.destroy()
    log("BATCH_PICKUP_OK")
    t.stack = _G.game.create_inventory(1)
    t.stack[1].set_stack({ name = "blueprint" })
    t.stack[1].set_blueprint_entities({
      { entity_number = 1, name = "iron-chest", position = { x = -1.5, y = 0.5 } },
      { entity_number = 2, name = "wooden-chest", position = { x = 1.5, y = 0.5 } },
    })
    storage.test_phase = "stock_bp"
  end
end
