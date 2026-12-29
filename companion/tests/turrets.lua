local function test_turrets(s, c, phase, say)
  local t = storage.freight
  local elapsed = _G.game.tick - t.start
  desktop.position = storage.test_leader.position
  desktop.cursor_stack = t.cursor[1]
  local sid = string.rep("d", 32)
  local function call(cmd, args)
    return dispatch(handlers, desktop, { cmd = cmd, args = args, session = sid }, sid, 45678)
  end
  local function order(a)
    action(desktop, "send", "test turret")
    local e = call("poll").event
    if e.alert then
      e = call("poll").event
    end
    assert(e.question)
    local result = call("propose", a)
    call("reply", { message = "Test" })
    return result
  end
  Factory.tick(desktop)
  Work.tick(handlers, desktop, say)
  local o = storage.companion_work and storage.companion_work.order
  if elapsed > 16500 then
    error(phase .. " stalled " .. tostring(storage.last_report))
  end
  if phase == "gun_start" and elapsed > 240 then
    link(desktop)
    call("poll")
    local f = desktop.force
    assert(call("map_pin", { op = "clear" }).error == "no_request")
    action(desktop, "send", "Отметь нефть")
    assert(call("poll").event.question)
    local manual = assert(f.add_chart_tag(s, { position = { 342, 111 }, text = "Mine" }))
    assert(call("map_pin", { op = "add", x = 327, y = 110, label = "[NO_AI]" }).error)
    assert(call("map_pin", { op = "add", x = -500000, y = 110, label = "Unknown" }).error == "uncharted")
    local a = { op = "add", x = 339.5, y = 118.5, label = "Нефть" }
    local pin = call("map_pin", a)
    assert(pin.id and call("map_pin", a).id == pin.id, api.table_to_json(pin))
    assert(call("map_pins", {}).rows[1].label == "Нефть")
    local ref = storage.companion_pins[desktop.index].rows[pin.id].tag
    assert(ref.valid and ref.text:find("Нефть"))
    assert(call("map_pin", { op = "remove", id = pin.id }).removed == 1 and not ref.valid)
    local b = call("map_pin", a)
    ref = storage.companion_pins[desktop.index].rows[b.id].tag
    ref.text = "Edited"
    assert(call("map_pin", a).id ~= b.id)
    assert(call("map_pin", { op = "clear" }).removed == 1)
    assert(ref.valid and manual.valid and call("map_pins", {}).total == 0)
    call("reply", { message = "Test" })
    log("MAP_PINS_OK")
    local function make(name, x, y)
      return assert(s.create_entity({ name = name, position = { x, y }, force = f }))
    end
    t.tank = make("storage-tank", 339.5, 118.5)
    assert(t.tank.insert_fluid({ name = "light-oil", amount = 13000 }) == 13000)
    t.water = make("pipe", 327.5, 106.5)
    assert(t.water.insert_fluid({ name = "water", amount = 50 }) == 50)
    for k, n in pairs({
      ["laser-turret"] = 1,
      ["flamethrower-turret"] = 1,
      pipe = 68,
      ["pipe-to-ground"] = 12,
      ["small-electric-pole"] = 12,
    }) do
      assert(c.insert({ name = k, count = n }) == n)
    end
    local result = order({
      action = "blueprint",
      op = "direct",
      x = 319,
      y = 105,
      edits = { { add = "laser-turret", x = 0, y = 0 }, { add = "flamethrower-turret", x = 3, y = 0.5 } },
    })
    assert(result.started and result.targets == 2, api.table_to_json(result))
    storage.test_phase = "gun_check"
  elseif phase == "gun_check" and not o and #storage.companion_blueprints.queue == 0 then
    local status = call("turret_scan", { x = 320, y = 105 })
    log("TURRETS " .. api.table_to_json(status))
    assert(status.total == 2 and status.ready == 2, api.table_to_json(status))
    local laser = s.find_entity("laser-turret", { 319, 105 })
    local gun = s.find_entity("flamethrower-turret", { 322, 105.5 })
    assert(laser.energy > 0 and laser.electric_network_id == t.grid.electric_network_id)
    assert(gun.get_fluid(2).amount > 0 and gun.get_fluid_segment_id(1) == t.tank.get_fluid_segment_id(1))
    assert(t.water.get_fluid_segment_fluid(1).name == "water" and t.water.get_fluid_segment_fluid(1).amount == 50)
    assert(c.get_item_count("pipe") < 68 and c.get_item_count("small-electric-pole") < 12)
    assert(s.count_entities_filtered({ area = { { 260, 50 }, { 500, 288 } }, type = "entity-ghost" }) == 0)
    assert(storage.last_report:find("2 verified, 0 unresolved", 1, true), storage.last_report)
    assert(call("map_pins", {}).total == 4)
    log("TURRET_SERVICE_OK")
    t.old = assert(s.create_entity({
      name = "flamethrower-turret",
      direction = 4,
      position = { 362.5, 118 },
      force = desktop.force,
    }))
    t.dry = assert(s.create_entity({ name = "pipe", position = { 361.5, 119.5 }, force = desktop.force }))
    assert(t.dry.get_fluid_segment_id(1) == t.old.get_fluid_segment_id(1))
    for y = 99, 139 do
      assert(s.create_entity({ name = "transport-belt", position = { 351.5, y + 0.5 }, force = desktop.force }))
    end
    local result = order({ action = "blueprint", op = "connect", id = t.old.unit_number, x = 362.5, y = 118 })
    assert(result.started and result.targets == 1 and not pending, api.table_to_json(result))
    storage.test_phase = "gun_existing"
  elseif phase == "gun_existing" and not o and #storage.companion_blueprints.queue == 0 then
    local status = call("turret_scan", { x = 362.5, y = 118, id = t.old.unit_number })
    assert(status.total == 1 and status.ready == 1 and t.old.direction == 4, api.table_to_json(status))
    assert(s.count_entities_filtered({ area = { { 347, 99 }, { 359, 140 } }, name = "pipe-to-ground" }) == 2)
    assert(s.count_entities_filtered({ area = { { 347, 99 }, { 359, 140 } }, name = "transport-belt" }) == 41)
    assert(t.dry.valid and t.dry.get_fluid_segment_id(1) == t.tank.get_fluid_segment_id(1))
    log("TURRET_RECONNECT_OK")
    local ghost = assert(s.create_entity({
      name = "entity-ghost",
      inner_name = "laser-turret",
      position = { 320, 85 },
      force = desktop.force,
    }))
    assert(c.insert({ name = "laser-turret", count = 1 }) == 1)
    local result = order({ action = "blueprint", op = "help", x = 320, y = 85 })
    assert(result.started and ghost.valid and result.targets == 1, api.table_to_json(result))
    storage.test_phase = "gun_shared"
  elseif phase == "gun_shared" and not o and #storage.companion_blueprints.queue == 0 then
    local gun = assert(s.find_entity("laser-turret", { 320, 85 }))
    assert(gun.electric_network_id == t.grid.electric_network_id and gun.energy > 0, storage.last_report)
    assert(storage.last_report:find("1 verified, 0 unresolved", 1, true), storage.last_report)
    log("TURRET_SHARED_OK")
    -- Remove the oil from the test supply. No report of a successful hookup.
    t.tank.clear_fluid_segment_fluid(1)
    t.lonely =
      assert(s.create_entity({ name = "flamethrower-turret", position = { 327, 157.5 }, force = desktop.force }))
    t.pipe_count = c.get_item_count("pipe")
    local result = order({ action = "blueprint", op = "connect", id = t.lonely.unit_number, x = 327, y = 157.5 })
    assert(result.started)
    storage.test_phase = "gun_empty"
  elseif phase == "gun_empty" and not o and #storage.companion_blueprints.queue == 0 then
    assert(
      c.get_item_count("pipe") == t.pipe_count and storage.last_report:find("0 verified, 1 unresolved", 1, true),
      storage.last_report
    )
    assert(call("turret_scan", { id = t.lonely.unit_number, x = 327, y = 157.5 }).ready == 0)
    t.extra =
      assert(s.create_entity({ name = "storage-tank", position = { 336.5, 162.5 }, force = desktop.force }))
    assert(t.extra.insert_fluid({ name = "crude-oil", amount = 13000 }) == 13000)
    assert(order({ action = "blueprint", op = "connect", id = t.lonely.unit_number, x = 327, y = 157.5 }).started)
    storage.test_phase = "gun_replan"
  elseif phase == "gun_replan" and o and o.project and o.project.service.plan then
    assert(o.project.service.plan.source == t.extra)
    t.extra.clear_fluid_segment_fluid(1)
    assert(t.extra.insert_fluid({ name = "water", amount = 4000 }) == 4000)
    storage.test_phase = "gun_stale"
  elseif phase == "gun_stale" and not o and #storage.companion_blueprints.queue == 0 then
    assert(
      c.get_item_count("pipe") == t.pipe_count and storage.last_report:find("0 verified, 1 unresolved", 1, true),
      storage.last_report
    )
    assert(not t.lonely.get_fluid(2) and t.extra.get_fluid_segment_fluid(1).name == "water")
    log("TURRET_STALE_OK")
    for _, v in pairs(storage.companion_pins[desktop.index].rows) do
      assert(v.expires)
      v.expires = _G.game.tick
    end
    Pins.tick()
    assert(call("map_pins", {}).total == 0)
    log("TEMP_PIN_EXPIRY_OK")
    storage.test_phase = "done"
  end
end
