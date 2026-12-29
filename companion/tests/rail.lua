local function rail_start(s, c)
  Work.stop(desktop)
  c.get_main_inventory().clear()
  for y = 60, 440, 80 do
    s.request_to_generate_chunks({ 301, y }, 2)
  end
  s.force_generate_chunk_requests()
  for _, e in pairs(s.find_entities_filtered({ area = { { 280, 50 }, { 335, 450 } } })) do
    if e.type ~= "character" then
      e.destroy()
    end
  end
  local tiles = {}
  for y = 50, 450 do
    for x = 280, 335 do
      tiles[#tiles + 1] = { name = "grass-1", position = { x, y } }
    end
  end
  s.set_tiles(tiles)
  assert(c.teleport({ 309, 82 }))
  local f = desktop.force
  local function make(name, x, y, d)
    return assert(s.create_entity({ name = name, force = f, position = { x, y }, direction = d or 0 }), name)
  end
  for y = 59, 441, 2 do
    make("straight-rail", 301, y)
  end
  local src = make("train-stop", 303, 81, defines.direction.north)
  local dst = make("train-stop", 299, 411, defines.direction.south)
  src.backer_name = "Pickup"
  dst.backer_name = "Drop"
  log(
    ("Rail stops %g,%g %g,%g connected %s %s"):format(
      src.position.x,
      src.position.y,
      dst.position.x,
      dst.position.y,
      tostring(src.connected_rail ~= nil),
      tostring(dst.connected_rail ~= nil)
    )
  )
  local front = make("locomotive", 301, 115, defines.direction.north)
  local car = make("cargo-wagon", 301, 122, defines.direction.north)
  local rear = make("locomotive", 301, 129, defines.direction.south)
  front.get_fuel_inventory().insert({ name = "coal", count = 40 })
  rear.get_fuel_inventory().insert({ name = "coal", count = 40 })
  local train = front.train
  assert(#train.carriages == 3, #train.carriages)
  local function stop(name)
    return { station = name, wait_conditions = { { type = "time", ticks = 480, compare_type = "and" } } }
  end
  train.schedule = { current = 1, records = { stop(src.backer_name), stop(dst.backer_name) } }
  train.manual_mode = false
  local corpse =
    assert(s.create_entity({ name = "character-corpse", position = { 309, 415 }, force = f, inventory_size = 16 }))
  local inv = assert(corpse.get_inventory(defines.inventory.character_corpse))
  log(
    "Remains "
      .. #inv
      .. " force "
      .. corpse.force.name
      .. " owner "
      .. tostring(corpse.character_corpse_player_index)
  )
  assert(inv.insert({ name = "stone-brick", count = 9 }) == 9)
  inv[2].set_stack({ name = "blueprint" })
  inv[2].label = "Keep these settings"
  Factory.changed(corpse)
  storage.rail_test = {
    human = make("character", 310, 82),
    front = front,
    train = train,
    src = src,
    dst = dst,
    corpse = corpse,
    car = car,
    since = _G.game.tick,
  }
  storage.test_leader = { surface = s, position = { x = 309, y = 82 }, connected = true }
  storage.test_phase = "rail_wait"
end

local function rail_test(s, c, phase, say)
  local t = storage.rail_test
  desktop.position = storage.test_leader.position
  Factory.tick(desktop)
  local train = t.train
  if (_G.game.tick - t.since) % 600 == 0 then
    log("Train state " .. train.state .. " y " .. t.front.position.y .. " c " .. c.position.y)
  end
  desktop.character = t.human
  desktop.get_main_inventory = function()
    return t.human.get_main_inventory()
  end
  Work.tick(handlers, desktop, say)
  RouteMap.tick(storage.agents.main)
  local layer = storage.companion_route_map
  if layer and layer.by_train and #layer.edges > 0 then
    local line = layer.edges[1][2]
    assert(line.render_mode == "chart" and line.color.r > line.color.b)
    local label = layer.marks[#layer.marks][3]
    if label.text:find("Recover items", 1, true) then
      t.rail_out = true
    end
    if label.text:find("Return recovered items", 1, true) then
      t.rail_home = true
    end
  end
  if phase == "rail_wait" and train.station == t.src then
    assert(not t.car.get_driver() and not train.manual_mode)
    assert(Factory.lookup(desktop, { kind = "corpses", item = "stone-brick" }).total == 1)
    local sources = Factory.sources(desktop, "factory", "stone-brick")
    local found = false
    for _, v in ipairs(sources) do
      if v == t.corpse then
        found = true
      end
    end
    assert(found)
    local o, r = Work.prepare(handlers, desktop, { action = "recover" })
    assert(o and not o.review, api.table_to_json(r))
    local _, ok = Work.begin(handlers, desktop, o)
    assert(ok and not c.destructible and desktop.character.destructible)
    local hp = c.health
    c.damage(10000, _G.game.forces.enemy, "physical")
    assert(c.valid and c.health == hp)
    log("IMMORTAL_OK")
    storage.test_phase = "rail_board"
  elseif phase == "rail_board" then
    assert(
      not train.manual_mode
        and train.schedule.records[1].station == "Pickup"
        and train.schedule.records[2].station == "Drop"
    )
    if c.vehicle then
      assert(c.vehicle.train == train)
      if c.get_item_count("stone-brick") == 9 then
        t.back = true
        if not t.stopped and train.speed ~= 0 then
          Work.stop(desktop)
          assert(c.vehicle and storage.companion_return)
          local delivery = assert(Work.prepare(handlers, desktop, { action = "recover" }))
          local _, ok, queued = Work.begin(handlers, desktop, delivery)
          assert(ok and queued == 1)
          t.stopped = true
          return
        end
      else
        t.ride = true
      end
    end
    if #Work.snapshot().tasks > 0 then
      return
    end
    assert(t.stopped and not storage.companion_return)
    assert(t.ride and t.back and not c.vehicle and c.position.y < 100, storage.last_report)
    assert(t.human.get_item_count("stone-brick") == 9 and c.get_item_count("stone-brick") == 0)
    local held = t.human.get_main_inventory().find_item_stack("blueprint")
    assert(held.valid_for_read and held.label == "Keep these settings")
    assert(t.car.get_inventory(defines.inventory.cargo_wagon).is_empty())
    assert(t.rail_out and t.rail_home, "Missing rail route on map")
    log("CHART_TRAIN_OK")
    log("TRAIN_TRIP_OK")
    log("RECOVERY_OK")
    storage.test_phase = "done"
  end
end
