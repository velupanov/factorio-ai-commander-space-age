local function test_turrets(s, c, phase, say)
  local t = storage.freight
  local elapsed = _G.game.tick - t.start
  desktop.position = storage.test_leader.position
  desktop.cursor_stack = t.cursor[1]
  local sid = string.rep("d", 32)
  local function call(cmd, args)
    return dispatch(handlers, desktop, { cmd = cmd, args = args, session = sid }, sid, 45678)
  end
  local function order(a, goal)
    action(desktop, "send", "test turret")
    local e = call("poll").event
    if e.alert then
      e = call("poll").event
    end
    assert(e.question)
    if goal then
      local accepted = dispatch(
        handlers,
        desktop,
        { cmd = "goal_plan", session = sid, turn_id = e.turn_id, revision = 0, args = goal },
        sid,
        45678
      )
      assert(accepted.goal and accepted.goal.step == 1)
    end
    local result = call("propose", a)
    call("reply", { message = "Test" })
    return result
  end
  Factory.tick(desktop)
  Work.tick(handlers, desktop, say)
  local o = storage.companion_work and storage.companion_work.order
  if elapsed > 27700 then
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

    local edits = {}
    for i = 0, 9 do
      edits[#edits + 1] = { add = "laser-turret", x = 3 * i, y = 0 }
    end
    for name, n in pairs({ ["laser-turret"] = 10, ["small-electric-pole"] = 20 }) do
      assert(c.insert({ name = name, count = n }) == n)
    end
    t.before = c.get_item_count("laser-turret")
    local result = order({ action = "blueprint", op = "direct", x = 281, y = 77, edits = edits }, {
      op = "start",
      title = "Перестроить оборону",
      steps = { "Поставить 10 турелей", "Проверить электричество" },
    })
    assert(Goals.snapshot(desktop).running and not Goals.event(desktop))
    assert(result.started and result.targets == 10, api.table_to_json(result))
    storage.test_phase = "gun_reduce"
  elseif phase == "gun_reduce" and o and o.project and o.project.built >= 2 then
    local v = call("task_targets", {}).rows[1]
    assert(v.active and v.built == 2 and v.count == 10 and v.remaining == 8, api.table_to_json(v))
    action(desktop, "send", "Хватит 5")
    local now = call("task_targets", {}).rows[1]
    assert(now.count == 5 and now.remaining == 3 and o.project.bill["laser-turret"] == 3, api.table_to_json(now))
    assert(call("revise_task", {}).error == "no_request")
    action(desktop, "send", "test edit")
    assert(call("poll").event.question)
    local args = { id = v.id, item = v.item, version = v.version, count = 7 }
    assert(call("revise_task", args).error == "task_changed")
    args.version = now.version
    args.count = 11
    assert(call("revise_task", args).error == "task_range")
    args.count = 6
    assert(call("revise_task", args).remaining == 4)
    assert(call("revise_task", args).error == "no_request")
    call("reply", { message = "Test" })
    action(desktop, "send", "хватит 5 турелей")
    assert(o.project.bill["laser-turret"] == 3)
    storage.test_phase = "gun_revised"
  elseif phase == "gun_revised" and not o and #storage.companion_blueprints.queue == 0 then
    local turrets = s.find_entities_filtered({ area = { { 276, 74 }, { 313, 80 } }, name = "laser-turret" })
    assert(#turrets == 5 and c.get_item_count("laser-turret") == t.before - 5, storage.last_report)
    for _, e in pairs(turrets) do
      assert(e.energy > 0, storage.last_report)
    end
    local next_turn = call("poll")
    local saved = next_turn.context.goal
    assert(next_turn.event.goal_turn and not saved.running and #saved.updates == 3)
    assert(saved.current_limit:find("5 laser%-turret") and not saved.current_limit:find("10 laser"))
    assert(saved.updates[3]:find("6 -> 5", 1, true) and #saved.reports == 1)
    local result = dispatch(handlers, desktop, {
      cmd = "goal_plan",
      session = sid,
      turn_id = next_turn.event.turn_id,
      revision = 0,
      args = {
        id = saved.id,
        version = saved.version,
        op = "advance",
        evidence = "5 турелей на месте",
      },
    }, sid, 45678)
    assert(result.goal.step == 2 and #result.goal.updates == 3)
    call("reply", { message = "Проверяю питание" })
    local verification = call("poll")
    assert(
      verification.event.goal_turn
        and verification.context.goal.step == 2
        and #verification.context.goal.completed == 1
    )
    local finished = dispatch(handlers, desktop, {
      cmd = "goal_plan",
      session = sid,
      turn_id = verification.event.turn_id,
      revision = 0,
      args = {
        id = saved.id,
        version = result.goal.version,
        op = "advance",
        evidence = "5 турелей с питанием",
      },
    }, sid, 45678)
    assert(finished.goal.status == "done")
    call("reply", { message = "Готово" })
    assert(not call("poll").event)
    log("GOAL_CORRECTION_OK")
    log("REVISED_TURRETS_OK")
    -- Exercise every selectable installed machine/recipe pair through
    -- the real ghost setter and verify it independently with get_recipe.
    local checked = 0
    for name, proto in pairs(prototypes.entity) do
      if
        proto.type == "assembling-machine"
        and not proto.fixed_recipe
        and proto.items_to_place_this
        and proto.items_to_place_this[1]
      then
        local x, y = 395 + proto.tile_width % 2 / 2, 80 + proto.tile_height % 2 / 2
        local ghost = assert(
          s.create_entity({ name = "entity-ghost", inner_name = name, force = desktop.force, position = { x, y } })
        )
        local offset
        repeat
          local page = call("recipe_catalog", { machine = name, offset = offset })
          for _, r in ipairs(page.rows) do
            local assigned =
              Recipes.ghost(desktop, { id = ghost.unit_number, ghost = true, x = x, y = y, recipe = r.name })
            assert(
              assigned.started and ghost.get_recipe().name == r.name,
              name .. "/" .. r.name .. " " .. api.table_to_json(assigned)
            )
            checked = checked + 1
          end
          offset = page.next_offset
        until not offset
        ghost.destroy()
      end
    end
    assert(checked >= 100)
    log("RECIPE_MATRIX_OK " .. checked)
    local fleet = call("recipe_catalog", { machine = "chemical-plant", product = "sulfur" })
    assert(fleet.total >= 1 and fleet.rows[1].products[1].name == "sulfur", api.table_to_json(fleet))
    assert(call("recipe_catalog", { machine = "stone-furnace" }).error == "recipe_fixed")
    local bad = order({
      action = "blueprint",
      op = "direct",
      x = 345,
      y = 70,
      edits = { { add = "chemical-plant", x = 0.5, y = 0.5, recipe = "iron-gear-wheel" } },
    })
    assert(bad.error == "recipe_machine", api.table_to_json(bad))
    local bp = call("blueprint_preview", {
      blank = true,
      x = 345,
      y = 70,
      edits = { { add = "chemical-plant", x = 0.5, y = 0.5, recipe = "sulfur" } },
    })
    assert(bp.draft and bp.rows[1].recipe == "sulfur", api.table_to_json(bp))
    local result = order({ action = "blueprint", op = "mark", draft = bp.draft })
    assert(result.marked == 1, api.table_to_json(result))
    local ghosts = call("ghost_search", { x = 345, y = 70, radius = 6, recipe = "sulfur" })
    local g = assert(ghosts.rows[1], api.table_to_json(ghosts))
    assert(g.name == "chemical-plant" and g.id and g.item == "chemical-plant")
    t.chem = g
    local change = { action = "set_recipe", id = g.id, ghost = true, x = g.x, y = g.y, recipe = "plastic-bar" }
    local edit = order(change)
    assert(edit.started and not edit.approval, api.table_to_json(edit))
    assert(call("ghost_search", { x = g.x, y = g.y, radius = 5, recipe = "plastic-bar" }).total == 1)
    local f = desktop.force
    assert(
      s.create_entity({ name = "tile-ghost", inner_name = "stone-path", position = { 349.5, 70.5 }, force = f })
    )
    assert(c.insert({ name = "stone-brick", count = 1 }) == 1)
    assert(c.insert({ name = "chemical-plant", count = 1 }) == 1)
    f.recipes["chemical-plant"].enabled = false
    assert(s.create_entity({ name = "entity-ghost", inner_name = "car", force = f, position = { 337, 69 } }))
    assert(c.insert({ name = "car", count = 1 }) == 1)
    local n = 3
    if prototypes.quality["uncommon"] then
      t.quality = true
      assert(s.create_entity({
        name = "entity-ghost",
        inner_name = "iron-chest",
        quality = "uncommon",
        position = { 342.5, 66.5 },
        force = f,
      }))
      local box = assert(s.create_entity({ name = "wooden-chest", position = { 330.5, 66.5 }, force = f }))
      assert(box.insert({ name = "iron-chest", quality = "uncommon", count = 1 }) == 1)
      assert(c.insert({ name = "iron-chest", count = 1 }) == 1)
      n = n + 1
    end
    local job = order({ action = "blueprint", op = "help", x = 345, y = 70 })
    assert(job.targets == n and job.need["stone-brick"] == 1, api.table_to_json(job))
    storage.test_phase = "gun_ghost"
  elseif phase == "gun_ghost" and not o and #storage.companion_blueprints.queue == 0 then
    assert(s.get_tile(349, 70).name == "stone-path")
    assert(
      s.count_entities_filtered({ type = "car", position = { 337, 69 }, radius = 3 }) == 1
        and c.get_item_count("car") == 0
    )
    if t.quality then
      assert(s.count_entities_filtered({
        position = { 342.5, 66.5 },
        radius = 0.1,
        name = "iron-chest",
        quality = "uncommon",
      }) == 1, "Missing uncommon chest")
      assert(c.get_main_inventory().get_item_count({ name = "iron-chest", quality = "normal" }) == 1)
    end
    local g = t.chem
    local entity = assert(s.find_entity("chemical-plant", { g.x, g.y }))
    assert(entity.get_recipe().name == "plastic-bar" and not desktop.force.recipes["chemical-plant"].enabled)
    log("TILE_AND_GHOST_RECIPE_OK")
    local edit = { action = "set_recipe", id = g.id, x = g.x, y = g.y, recipe = "sulfur", ghost = true }
    assert(order(edit).error == "recipe_target")
    local data = call("map_search", { x = g.x, y = g.y, radius = 2, name = "chemical-plant" })
    edit.id, edit.ghost = data.rows[1].id, false
    assert(edit.id == entity.unit_number)
    local review = order(edit)
    assert(review.approval and entity.get_recipe().name == "plastic-bar", api.table_to_json(review))
    entity.set_recipe("sulfuric-acid")
    action(desktop, "approve")
    assert(entity.get_recipe().name == "sulfuric-acid" and not storage.companion_work.order)
    assert(order(edit).approval)
    action(desktop, "approve")
    storage.test_phase = "gun_machine"
  elseif phase == "gun_machine" and not o then
    assert(
      s.find_entity("chemical-plant", { t.chem.x, t.chem.y }).get_recipe().name == "sulfur",
      storage.last_report
    )
    log("LIVE_RECIPE_REVIEW_OK")
    c.get_main_inventory().clear()
    assert(c.insert({ name = "iron-plate", count = 40 }) == 40)
    assert(order({ action = "craft", item = "iron-gear-wheel", count = 10 }).started)
    storage.test_phase = "gun_craft"
  elseif phase == "gun_craft" and c.crafting_queue_size > 0 and c.get_item_count("iron-gear-wheel") >= 2 then
    action(desktop, "send", "хватит 5")
    assert(o.count == 5)
    storage.test_phase = "gun_crafted"
  elseif phase == "gun_crafted" and not o then
    assert(c.get_item_count("iron-gear-wheel") == 5 and c.get_item_count("iron-plate") == 30, storage.last_report)
    log("TRIM_CRAFT_OK")
    for x = 505, 921, 96 do
      s.request_to_generate_chunks({ x, 75 }, 2)
    end
    s.force_generate_chunk_requests()
    for _, e in pairs(s.find_entities_filtered({ area = { { 387, 60 }, { 928, 87 } } })) do
      if e.type ~= "character" then
        e.destroy()
      end
    end
    local land = {}
    for x = 387, 928 do
      for y = 60, 87 do
        land[#land + 1] = { name = "grass-1", position = { x, y } }
      end
    end
    s.set_tiles(land)
    local f = desktop.force
    f.recipes["iron-chest"].enabled = false
    assert(c.insert({ name = "iron-chest", count = 1 }) == 1)
    local result = order({
      action = "blueprint",
      op = "direct",
      x = 911,
      y = 74,
      edits = {
        { add = "iron-chest", x = 0.5, y = 0.5 },
      },
    })
    assert(result.started and not s.find_entity("iron-chest", { 911.5, 74.5 }), api.table_to_json(result))
    storage.test_phase = "gun_remote"
  elseif phase == "gun_remote" then
    if c.position.x > 525 and c.position.x < 760 then
      t.walked = true
    end
    if not o and #storage.companion_blueprints.queue == 0 then
      assert(t.walked and c.position.x > 900 and storage.test_leader.position.x == 300, storage.last_report)
      assert(s.find_entity("iron-chest", { 911.5, 74.5 }) and c.get_item_count("iron-chest") == 0)
      log("DISTANT_BUILD_OK")
      storage.test_phase = "done"
    end
  end
end
