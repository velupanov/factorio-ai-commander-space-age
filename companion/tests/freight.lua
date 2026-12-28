local function freight_start(s, c)
  Work.stop(desktop)
  local f = desktop.force
  c.get_main_inventory().clear()
  s.request_to_generate_chunks({ 380, 170 }, 5)
  s.force_generate_chunk_requests()
  for _, e in pairs(s.find_entities_filtered({ area = { { 260, 50 }, { 502, 290 } } })) do
    if e.type ~= "character" then
      e.destroy()
    end
  end
  local tiles = {}
  for x = 260, 501 do
    for y = 50, 289 do
      tiles[#tiles + 1] = { name = "grass-1", position = { x, y } }
    end
  end
  s.set_tiles(tiles)
  assert(c.teleport({ 304, 104 }))
  local function make(name, x, y)
    return assert(s.create_entity({ name = name, position = { x, y }, force = f }))
  end
  local gen = make("electric-energy-interface", 300, 96)
  gen.power_production = 5000000
  gen.energy = 5000000
  local t =
    { start = _G.game.tick, gen = gen, grid = make("substation", 300, 100), cursor = _G.game.create_inventory(1) }
  for x = 426, 441 do
    for y = 187, 204 do
      assert(s.create_entity({ name = "iron-ore", position = { x + 0.5, y + 0.5 }, amount = 5000 }))
    end
  end
  for _, recipe in pairs(f.recipes) do
    recipe.enabled = true
  end
  storage.freight = t
  storage.test_leader = { surface = s, position = { x = 300, y = 104 }, connected = true }
  storage.test_phase = "freight_power"
end
local function freight_test(s, c, phase, say)
  local t = storage.freight
  desktop.position = storage.test_leader.position
  desktop.cursor_stack = t.cursor[1]
  local sid = string.rep("d", 32)
  local function call(name, args)
    return dispatch(handlers, desktop, { cmd = name, args = args, session = sid }, sid, 45678)
  end
  local function request(a)
    action(desktop, "send", "test " .. a.action)
    local evt = call("poll").event
    if evt.alert then
      evt = call("poll").event
    end
    assert(evt.question)
    local r = call("propose", a)
    call("reply", { message = "Test" })
    return r
  end
  local function supply(r)
    for item, n in pairs(r.need) do
      assert(c.insert({ name = item, count = n }) == n, item)
    end
  end
  Factory.tick(desktop)
  local elapsed = _G.game.tick - t.start
  if elapsed % 600 == 0 and t.w then
    local w = t.w
    log(
      "Progress "
        .. w.index
        .. " "
        .. (w.phase or "-")
        .. " "
        .. c.position.x
        .. ","
        .. c.position.y
        .. " train "
        .. tostring(w.train and w.train.valid and w.train.state)
    )
  end
  Work.tick(handlers, desktop, say)
  if phase == "freight_power" and elapsed > 240 then
    link(desktop)
    call("poll")
    local auto = call("preview_freight", { action = "freight", item = "iron-ore" })
    assert(auto.need and auto.need.rail and auto.need["train-stop"] == 2 and not pending, api.table_to_json(auto))
    log("AUTO_DEPOSIT_OK")
    local args = { action = "freight", item = "iron-ore", x = 433, y = 195 }
    local r = call("preview_freight", args)
    log("Bill " .. api.table_to_json(r))
    assert(r.need and r.need.rail > 50 and r.need.locomotive == 2 and r.need["rail-signal"] >= 2 and not pending)
    supply(r)
    local order = request(args)
    assert(order.started and not pending, api.table_to_json(order))
    t.w = storage.companion_work.order.works
    storage.test_phase = "freight_ship"
  elseif phase == "freight_ship" and not storage.companion_work.order then
    local w = t.w
    assert(w.arrived and w.loaded and w.outputs and w.train and not w.train.manual_mode, storage.last_report)
    assert(w.outputs[1].get_item_count("iron-ore") + w.outputs[2].get_item_count("iron-ore") > 0)
    assert(c.get_item_count("rail") == 0 and c.get_item_count("locomotive") == 0)
    log("DELIVERED_ORE_OK")
    local train = w.train
    train.manual_mode = true
    local pos = train.locomotives.front_movers[1].position
    local args = {
      action = "schedule",
      x = pos.x,
      y = pos.y,
      load_x = w.load.position.x,
      load_y = w.load.position.y,
      unload_x = w.unload.position.x,
      unload_y = w.unload.position.y,
    }
    local r = request(args)
    assert(r.approval and pending and train.manual_mode, api.table_to_json(r))
    w.load.backer_name = "Renamed"
    action(desktop, "approve")
    assert(not storage.companion_work.order and train.manual_mode)
    assert(request(args).approval)
    action(desktop, "approve")
    storage.test_phase = "freight_schedule"
  elseif phase == "freight_schedule" and not storage.companion_work.order then
    assert(not t.w.train.manual_mode and t.w.train.schedule.records[1].station == "Renamed")
    log("TRAIN_APPROVAL_OK")
    local enemy = assert(s.create_entity({ name = "small-spitter", position = { 300, 66 }, force = "enemy" }))
    local scan = call("defense_scan", {})
    assert(scan.spitters >= 1 and scan.side == "north", api.table_to_json(scan))
    enemy.destroy()
    local r = request({ action = "fortify", op = "mark", side = "north" })
    assert(
      r.marked == 18 and r.copied and desktop.cursor_stack.get_blueprint_entity_count() == 18,
      api.table_to_json(r)
    )
    assert(s.count_entities_filtered({
      position = { 300, 86 },
      radius = 24,
      type = "entity-ghost",
      force = desktop.force,
    }) == 18)
    log("DEFENSE_MARK_OK")
    local order = request({ action = "fortify", op = "build", side = "west" })
    assert(order.started, api.table_to_json(order))
    supply(order)
    storage.test_phase = "freight_defense"
  elseif phase == "freight_defense" and not storage.companion_work.order then
    local guns = s.find_entities_filtered({
      position = { 300, 104 },
      radius = 46,
      type = "ammo-turret",
      force = desktop.force,
    })
    assert(
      #guns == 2
        and guns[1].get_item_count("firearm-magazine") == 10
        and guns[2].get_item_count("firearm-magazine") == 10,
      storage.last_report
    )
    assert(
      s.count_entities_filtered({ position = { 300, 104 }, radius = 46, type = "wall", force = desktop.force })
        == 16
    )
    log("DEFENSE_BUILD_OK")
    t.tree = assert(s.create_entity({ name = "tree-01", position = { 345, 255 }, force = "neutral" }))
    local rail = request({ action = "rail", x = 295, y = 255, end_x = 397, end_y = 255 })
    assert(rail.approval and rail.clear == 1 and t.tree.valid, api.table_to_json(rail))
    assert(rail.need["train-stop"] == 2 and rail.need["rail-signal"] >= 2 and not rail.need.locomotive)
    supply(rail)
    action(desktop, "approve")
    t.track = assert(storage.companion_work.order.works)
    storage.test_phase = "freight_track"
  elseif phase == "freight_track" and not storage.companion_work.order then
    assert(
      not t.tree.valid
        and t.track.load
        and t.track.unload
        and t.track.load.connected_rail
        and t.track.unload.connected_rail,
      storage.last_report
    )
    assert(c.get_item_count("rail") == 0 and c.get_item_count("rail-signal") == 0)
    t.cursor.destroy()
    desktop.cursor_stack = nil
    log("STRAIGHT_RAIL_CLEAR_OK")
    storage.test_phase = "done"
  end
end
